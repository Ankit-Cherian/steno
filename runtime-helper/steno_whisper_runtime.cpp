#include "whisper.h"

#include "steno_prompt_scoring.h"
#include "steno_prompt_verification.h"
#include "steno_window_recovery.h"

#include <algorithm>
#include <atomic>
#include <chrono>
#include <cfloat>
#include <cerrno>
#include <cmath>
#include <condition_variable>
#include <cstdint>
#include <cstdlib>
#include <cstring>
#include <fstream>
#include <iterator>
#include <limits>
#include <memory>
#include <mutex>
#include <optional>
#include <sstream>
#include <string>
#include <thread>
#include <vector>

#include <unistd.h>
#include <sys/event.h>

namespace {

whisper_vad_context_params bounded_vad_context_parameters(
    unsigned hardware_threads = std::thread::hardware_concurrency()
) {
    auto parameters = whisper_vad_default_context_params();
    // Requesting more VAD workers than available CPUs can severely slow inference.
    parameters.n_threads = static_cast<int>(std::min(
        static_cast<unsigned>(parameters.n_threads), std::max(1u, hardware_threads)
    ));
    return parameters;
}

constexpr uint32_t kMagic = 0x53545752;
constexpr uint16_t kVersion1 = 1;
constexpr uint16_t kVersion2 = 2;
constexpr uint32_t kMaximumPayloadBytes = 64U * 1024U * 1024U;
constexpr uint32_t kMaximumStringBytes = 1024U * 1024U;
constexpr uint32_t kMaximumAudioAppendBytes = 32U * 1024U;
constexpr uint32_t kMaximumHypothesisBytes = 1024U * 1024U;
constexpr size_t kPreviewWindowSamples = 12U * WHISPER_SAMPLE_RATE;
constexpr uint64_t kMaximumStreamSamples = 12ULL * 60ULL * 60ULL * WHISPER_SAMPLE_RATE;
constexpr uint64_t kFNV1aOffsetBasis = 14695981039346656037ULL;
constexpr uint64_t kFNV1aPrime = 1099511628211ULL;

enum class ObservedBackend : int {
    Unknown = 0,
    CPU = 1,
    Metal = 2,
};

std::atomic<ObservedBackend> g_observed_backend{ObservedBackend::Unknown};
std::atomic<uint64_t> g_backend_error_epoch{0};
uint32_t g_current_asr_context_count = 0;
uint32_t g_peak_asr_context_count = 0;

void record_asr_context_constructed() {
    ++g_current_asr_context_count;
    g_peak_asr_context_count = std::max(
        g_peak_asr_context_count,
        g_current_asr_context_count
    );
}

// The encoded all-zero reference window used by prompt verification, created
// on first use and kept for the lifetime of the loaded model.
steno::SilentReference g_silent_reference;

void free_asr_context(whisper_context * context) {
    if (context == nullptr) {
        return;
    }
    // The reference state belongs to this model and must not outlive it.
    g_silent_reference.release();
    whisper_free(context);
    --g_current_asr_context_count;
}

void observe_backend_log(ggml_log_level level, const char * message, void *) {
    if (level == GGML_LOG_LEVEL_ERROR) {
        g_backend_error_epoch.fetch_add(1, std::memory_order_relaxed);
    }
    if (message == nullptr) {
        return;
    }
    if (std::strstr(message, "found GPU device") != nullptr) {
        g_observed_backend.store(ObservedBackend::Metal, std::memory_order_relaxed);
    } else if (std::strstr(message, "no GPU found") != nullptr
        || std::strstr(message, "failed to initialize") != nullptr) {
        g_observed_backend.store(ObservedBackend::CPU, std::memory_order_relaxed);
    }
}
constexpr uint32_t kIdentitySchemaVersion = 2;
// streaming | identity acknowledgements | cooperative cancellation |
// terminal acknowledgements | preview speech evidence | correlated errors |
// ASR context telemetry
constexpr uint32_t kRuntimeCapabilities = 0x7f;
constexpr size_t kMaximumIdentityBytes = 128;

// Frame headers and integer payload fields use network byte order. AudioAppend
// carries little-endian signed 16-bit mono PCM because it mirrors the WAV data.
// Length-prefixed strings use a UInt32 byte count; UINT32_MAX represents nil.
enum class Operation : uint16_t {
    Load = 1,
    Ready = 2,
    Transcribe = 3,
    Result = 4,
    Error = 5,
    Shutdown = 6,
    Stopped = 7,
    Cancelled = 8,
    StreamStart = 9,
    StreamStarted = 10,
    AudioAppend = 11,
    AudioAccepted = 12,
    StreamDecode = 13,
    Hypothesis = 14,
    StreamFinish = 15,
    FinalResult = 16,
    StreamCancel = 17,
};

enum class ErrorCategory : uint32_t {
    Protocol = 1,
    ModelLoad = 2,
    Audio = 3,
    Inference = 4,
    Internal = 5,
    VADIntegrity = 6,
};

enum class PreviewSpeechEvidence : uint32_t {
    Unknown = 0,
    NoSpeech = 1,
    Speech = 2,
};

struct Frame {
    uint16_t version = kVersion1;
    Operation operation = Operation::Error;
    uint8_t request_id[16] = {};
    uint64_t generation = 0;
    std::vector<uint8_t> payload;
};

struct RequestConfiguration {
    int threads = 1;
    int beam_size = 5;
    int best_of = 5;
    bool suppress_non_speech_tokens = true;
    std::string audio_path;
    std::string language;
    std::string prompt;
    std::string suppress_regex;
    std::string vad_model_path;
    std::string vad_identity;
    std::string vocabulary_prompt;
};

struct RuntimeIdentity {
    std::string runtime;
    std::string model;
    std::string vad;
};

struct TimeMapping {
    int64_t processed_time = 0;
    int64_t original_time = 0;
};

struct PreparedAudio {
    std::vector<float> samples;
    std::vector<TimeMapping> time_mapping;
    bool speech_detected = true;
};

class PayloadReader {
public:
    explicit PayloadReader(const std::vector<uint8_t> & data) : data_(data) {}

    bool read_u32(uint32_t & value) {
        if (offset_ + 4 > data_.size()) {
            return false;
        }
        value = (static_cast<uint32_t>(data_[offset_]) << 24)
              | (static_cast<uint32_t>(data_[offset_ + 1]) << 16)
              | (static_cast<uint32_t>(data_[offset_ + 2]) << 8)
              | static_cast<uint32_t>(data_[offset_ + 3]);
        offset_ += 4;
        return true;
    }

    bool read_u64(uint64_t & value) {
        if (offset_ + 8 > data_.size()) {
            return false;
        }
        value = 0;
        for (int index = 0; index < 8; ++index) {
            value = (value << 8) | data_[offset_ + static_cast<size_t>(index)];
        }
        offset_ += 8;
        return true;
    }

    bool read_bytes(size_t count, const uint8_t *& value) {
        if (count > data_.size() - offset_) {
            return false;
        }
        value = data_.data() + offset_;
        offset_ += count;
        return true;
    }

    bool read_string(std::string & value, bool optional = false) {
        uint32_t size = 0;
        if (!read_u32(size)) {
            return false;
        }
        if (optional && size == std::numeric_limits<uint32_t>::max()) {
            value.clear();
            return true;
        }
        if (size > kMaximumStringBytes || offset_ + size > data_.size()) {
            return false;
        }
        value.assign(reinterpret_cast<const char *>(data_.data() + offset_), size);
        offset_ += size;
        return true;
    }

    bool exhausted() const {
        return offset_ == data_.size();
    }

private:
    const std::vector<uint8_t> & data_;
    size_t offset_ = 0;
};

bool read_exact(int fd, void * destination, size_t count) {
    auto * bytes = static_cast<uint8_t *>(destination);
    size_t offset = 0;
    while (offset < count) {
        const ssize_t result = read(fd, bytes + offset, count - offset);
        if (result < 0 && errno == EINTR) {
            continue;
        }
        if (result <= 0) {
            return false;
        }
        offset += static_cast<size_t>(result);
    }
    return true;
}

bool write_exact(int fd, const void * source, size_t count) {
    const auto * bytes = static_cast<const uint8_t *>(source);
    size_t offset = 0;
    while (offset < count) {
        const ssize_t result = write(fd, bytes + offset, count - offset);
        if (result < 0 && errno == EINTR) {
            continue;
        }
        if (result <= 0) {
            return false;
        }
        offset += static_cast<size_t>(result);
    }
    return true;
}

uint16_t read_u16(const uint8_t * bytes) {
    return static_cast<uint16_t>((static_cast<uint16_t>(bytes[0]) << 8) | bytes[1]);
}

uint32_t read_u32(const uint8_t * bytes) {
    return (static_cast<uint32_t>(bytes[0]) << 24)
         | (static_cast<uint32_t>(bytes[1]) << 16)
         | (static_cast<uint32_t>(bytes[2]) << 8)
         | static_cast<uint32_t>(bytes[3]);
}

uint64_t read_u64(const uint8_t * bytes) {
    uint64_t value = 0;
    for (int index = 0; index < 8; ++index) {
        value = (value << 8) | bytes[index];
    }
    return value;
}

void write_u16(uint8_t * bytes, uint16_t value) {
    bytes[0] = static_cast<uint8_t>((value >> 8) & 0xff);
    bytes[1] = static_cast<uint8_t>(value & 0xff);
}

void write_u32(uint8_t * bytes, uint32_t value) {
    bytes[0] = static_cast<uint8_t>((value >> 24) & 0xff);
    bytes[1] = static_cast<uint8_t>((value >> 16) & 0xff);
    bytes[2] = static_cast<uint8_t>((value >> 8) & 0xff);
    bytes[3] = static_cast<uint8_t>(value & 0xff);
}

void write_u64(uint8_t * bytes, uint64_t value) {
    for (int index = 7; index >= 0; --index) {
        bytes[index] = static_cast<uint8_t>(value & 0xff);
        value >>= 8;
    }
}

bool read_frame(Frame & frame, uint16_t expected_version) {
    uint8_t header[36] = {};
    if (!read_exact(STDIN_FILENO, header, sizeof(header))) {
        return false;
    }
    const uint16_t version = read_u16(header + 4);
    if (read_u32(header) != kMagic || version != expected_version) {
        return false;
    }
    const auto raw_operation = read_u16(header + 6);
    const uint16_t maximum_operation = version == kVersion1
        ? static_cast<uint16_t>(Operation::Cancelled)
        : static_cast<uint16_t>(Operation::StreamCancel);
    if (raw_operation < static_cast<uint16_t>(Operation::Load)
        || raw_operation > maximum_operation) {
        return false;
    }
    frame.version = version;
    frame.operation = static_cast<Operation>(raw_operation);
    std::memcpy(frame.request_id, header + 8, sizeof(frame.request_id));
    frame.generation = read_u64(header + 24);
    const uint32_t payload_size = read_u32(header + 32);
    if (payload_size > kMaximumPayloadBytes) {
        return false;
    }
    frame.payload.resize(payload_size);
    return payload_size == 0 || read_exact(STDIN_FILENO, frame.payload.data(), payload_size);
}

bool write_frame(const Frame & frame) {
    if (frame.payload.size() > kMaximumPayloadBytes) {
        return false;
    }
    uint8_t header[36] = {};
    write_u32(header, kMagic);
    write_u16(header + 4, frame.version);
    write_u16(header + 6, static_cast<uint16_t>(frame.operation));
    std::memcpy(header + 8, frame.request_id, sizeof(frame.request_id));
    write_u64(header + 24, frame.generation);
    write_u32(header + 32, static_cast<uint32_t>(frame.payload.size()));
    return write_exact(STDOUT_FILENO, header, sizeof(header))
        && (frame.payload.empty() || write_exact(STDOUT_FILENO, frame.payload.data(), frame.payload.size()));
}

Frame response_frame(const Frame & request, Operation operation) {
    Frame response;
    response.version = request.version;
    response.operation = operation;
    std::memcpy(response.request_id, request.request_id, sizeof(response.request_id));
    response.generation = request.generation;
    return response;
}

bool write_error(const Frame & request, ErrorCategory category) {
    Frame response = response_frame(request, Operation::Error);
    response.payload.resize(4);
    write_u32(response.payload.data(), static_cast<uint32_t>(category));
    return write_frame(response);
}

uint16_t read_le_u16(const uint8_t * bytes) {
    return static_cast<uint16_t>(bytes[0] | (static_cast<uint16_t>(bytes[1]) << 8));
}

uint32_t read_le_u32(const uint8_t * bytes) {
    return static_cast<uint32_t>(bytes[0])
         | (static_cast<uint32_t>(bytes[1]) << 8)
         | (static_cast<uint32_t>(bytes[2]) << 16)
         | (static_cast<uint32_t>(bytes[3]) << 24);
}

bool read_pcm_wave_bytes(const std::string & path, std::vector<uint8_t> & pcm_bytes) {
    std::ifstream input(path, std::ios::binary | std::ios::ate);
    if (!input) {
        return false;
    }
    const std::streamsize size = input.tellg();
    if (size < 44 || size > 256 * 1024 * 1024) {
        return false;
    }
    input.seekg(0, std::ios::beg);
    std::vector<uint8_t> bytes(static_cast<size_t>(size));
    if (!input.read(reinterpret_cast<char *>(bytes.data()), size)) {
        return false;
    }
    if (std::memcmp(bytes.data(), "RIFF", 4) != 0 || std::memcmp(bytes.data() + 8, "WAVE", 4) != 0) {
        return false;
    }

    uint16_t format = 0;
    uint16_t channels = 0;
    uint32_t sample_rate = 0;
    uint16_t bits_per_sample = 0;
    const uint8_t * audio_data = nullptr;
    uint32_t audio_size = 0;

    size_t offset = 12;
    while (offset + 8 <= bytes.size()) {
        const uint8_t * chunk = bytes.data() + offset;
        const uint32_t chunk_size = read_le_u32(chunk + 4);
        const size_t content_offset = offset + 8;
        if (content_offset + chunk_size > bytes.size()) {
            return false;
        }
        if (std::memcmp(chunk, "fmt ", 4) == 0 && chunk_size >= 16) {
            const uint8_t * format_bytes = bytes.data() + content_offset;
            format = read_le_u16(format_bytes);
            channels = read_le_u16(format_bytes + 2);
            sample_rate = read_le_u32(format_bytes + 4);
            bits_per_sample = read_le_u16(format_bytes + 14);
        } else if (std::memcmp(chunk, "data", 4) == 0) {
            audio_data = bytes.data() + content_offset;
            audio_size = chunk_size;
        }
        offset = content_offset + chunk_size + (chunk_size & 1U);
    }

    if (format != 1 || channels != 1 || sample_rate != WHISPER_SAMPLE_RATE
        || bits_per_sample != 16 || audio_data == nullptr || (audio_size % 2) != 0) {
        return false;
    }

    pcm_bytes.assign(audio_data, audio_data + audio_size);
    return true;
}

bool read_pcm_wave(const std::string & path, std::vector<float> & samples) {
    std::vector<uint8_t> pcm_bytes;
    if (!read_pcm_wave_bytes(path, pcm_bytes)) {
        return false;
    }
    const size_t sample_count = pcm_bytes.size() / 2;
    samples.resize(sample_count);
    for (size_t index = 0; index < sample_count; ++index) {
        const uint16_t raw = read_le_u16(pcm_bytes.data() + index * 2);
        const int16_t value = static_cast<int16_t>(raw);
        samples[index] = static_cast<float>(value) / 32768.0f;
    }
    return true;
}

uint64_t fnv1a_update(uint64_t hash, const uint8_t * bytes, size_t count) {
    for (size_t index = 0; index < count; ++index) {
        hash ^= bytes[index];
        hash *= kFNV1aPrime;
    }
    return hash;
}

bool is_opaque_identity(const std::string & value, bool permits_empty);

bool parse_request(const Frame & frame, RequestConfiguration & request) {
    PayloadReader reader(frame.payload);
    uint32_t threads = 0;
    uint32_t beam_size = 0;
    uint32_t best_of = 0;
    uint32_t flags = 0;
    if (!reader.read_u32(threads) || !reader.read_u32(beam_size)
        || !reader.read_u32(best_of) || !reader.read_u32(flags)
        || !reader.read_string(request.audio_path)
        || !reader.read_string(request.language)
        || !reader.read_string(request.prompt, true)
        || !reader.read_string(request.suppress_regex, true)
        || !reader.read_string(request.vad_model_path, true)) {
        return false;
    }
    if (threads == 0 || threads > 128 || beam_size == 0 || beam_size > 128
        || best_of == 0 || best_of > 128 || (flags & ~0x7U) != 0) {
        return false;
    }
    // Frames without the vocabulary-prompt flag parse exactly as before.
    const bool vocabulary_present = (flags & (1U << 2)) != 0;
    if (vocabulary_present && !reader.read_string(request.vocabulary_prompt)) {
        return false;
    }
    if (!reader.exhausted() || vocabulary_present == request.vocabulary_prompt.empty()) {
        return false;
    }
    request.threads = static_cast<int>(threads);
    request.beam_size = static_cast<int>(beam_size);
    request.best_of = static_cast<int>(best_of);
    request.suppress_non_speech_tokens = (flags & (1U << 0)) != 0;
    const bool vad_enabled = (flags & (1U << 1)) != 0;
    if (vad_enabled != !request.vad_model_path.empty()) {
        return false;
    }
    return !request.audio_path.empty() && !request.language.empty();
}

bool parse_stream_configuration(PayloadReader & reader, RequestConfiguration & request) {
    uint32_t threads = 0;
    uint32_t beam_size = 0;
    uint32_t best_of = 0;
    uint32_t flags = 0;
    if (!reader.read_u32(threads) || !reader.read_u32(beam_size)
        || !reader.read_u32(best_of) || !reader.read_u32(flags)
        || !reader.read_string(request.language)
        || !reader.read_string(request.prompt, true)
        || !reader.read_string(request.suppress_regex, true)
        || !reader.read_string(request.vad_model_path, true)
        || !reader.read_string(request.vad_identity)) {
        return false;
    }
    if (threads == 0 || threads > 128 || beam_size == 0 || beam_size > 128
        || best_of == 0 || best_of > 128 || (flags & ~0x7U) != 0
        || request.language.empty()) {
        return false;
    }
    // Frames without the vocabulary-prompt flag parse exactly as before.
    const bool vocabulary_present = (flags & (1U << 2)) != 0;
    if (vocabulary_present && !reader.read_string(request.vocabulary_prompt)) {
        return false;
    }
    if (vocabulary_present == request.vocabulary_prompt.empty()) {
        return false;
    }
    request.threads = static_cast<int>(threads);
    request.beam_size = static_cast<int>(beam_size);
    request.best_of = static_cast<int>(best_of);
    request.suppress_non_speech_tokens = (flags & (1U << 0)) != 0;
    const bool vad_enabled = (flags & (1U << 1)) != 0;
    return vad_enabled == !request.vad_model_path.empty()
        && vad_enabled == !request.vad_identity.empty()
        && is_opaque_identity(request.vad_identity, true);
}

void append_u32(std::vector<uint8_t> & payload, uint32_t value) {
    const size_t offset = payload.size();
    payload.resize(offset + 4);
    write_u32(payload.data() + offset, value);
}

void append_u16(std::vector<uint8_t> & payload, uint16_t value) {
    const size_t offset = payload.size();
    payload.resize(offset + 2);
    write_u16(payload.data() + offset, value);
}

void append_u64(std::vector<uint8_t> & payload, uint64_t value) {
    const size_t offset = payload.size();
    payload.resize(offset + 8);
    write_u64(payload.data() + offset, value);
}

void append_string(std::vector<uint8_t> & payload, const std::string & value) {
    append_u32(payload, static_cast<uint32_t>(value.size()));
    payload.insert(payload.end(), value.begin(), value.end());
}

bool is_opaque_identity(const std::string & value, bool permits_empty = false) {
    if (value.empty()) {
        return permits_empty;
    }
    if (value.size() > kMaximumIdentityBytes) {
        return false;
    }
    return std::all_of(value.begin(), value.end(), [](unsigned char byte) {
        return (byte >= 'a' && byte <= 'z')
            || (byte >= 'A' && byte <= 'Z')
            || (byte >= '0' && byte <= '9')
            || byte == '-';
    });
}

void append_identity_payload(
    std::vector<uint8_t> & payload,
    const RuntimeIdentity & identity
) {
    append_u32(payload, kIdentitySchemaVersion);
    append_u32(payload, kRuntimeCapabilities);
    append_string(payload, identity.runtime);
    append_string(payload, identity.model);
    append_string(payload, identity.vad);
    append_u32(payload, g_current_asr_context_count);
    append_u32(payload, g_peak_asr_context_count);
}

bool same_request_identity(const Frame & lhs, const Frame & rhs) {
    return lhs.generation == rhs.generation
        && std::memcmp(lhs.request_id, rhs.request_id, sizeof(lhs.request_id)) == 0;
}

uint64_t monotonic_nanoseconds() {
    return static_cast<uint64_t>(std::chrono::duration_cast<std::chrono::nanoseconds>(
        std::chrono::steady_clock::now().time_since_epoch()
    ).count());
}

std::string json_escape(const char * value) {
    std::ostringstream output;
    const auto * bytes = reinterpret_cast<const unsigned char *>(value == nullptr ? "" : value);
    for (size_t index = 0; bytes[index] != 0; ++index) {
        const unsigned char byte = bytes[index];
        switch (byte) {
        case '\"': output << "\\\""; break;
        case '\\': output << "\\\\"; break;
        case '\b': output << "\\b"; break;
        case '\f': output << "\\f"; break;
        case '\n': output << "\\n"; break;
        case '\r': output << "\\r"; break;
        case '\t': output << "\\t"; break;
        default:
            if (byte < 0x20) {
                static constexpr char kHex[] = "0123456789abcdef";
                output << "\\u00" << kHex[(byte >> 4) & 0xf] << kHex[byte & 0xf];
            } else {
                output << static_cast<char>(byte);
            }
        }
    }
    return output.str();
}

int centiseconds_to_samples(int64_t centiseconds) {
    return static_cast<int>((centiseconds / 100.0) * WHISPER_SAMPLE_RATE + 0.5);
}

int64_t samples_to_centiseconds(int samples) {
    return static_cast<int64_t>((samples / static_cast<double>(WHISPER_SAMPLE_RATE)) * 100.0 + 0.5);
}

int64_t map_processed_to_original_time(
    int64_t processed_time,
    const std::vector<TimeMapping> & mapping
) {
    if (mapping.empty()) {
        return processed_time;
    }
    if (processed_time <= mapping.front().processed_time) {
        return mapping.front().original_time;
    }
    if (processed_time >= mapping.back().processed_time) {
        return mapping.back().original_time;
    }

    const auto upper = std::lower_bound(
        mapping.begin(),
        mapping.end(),
        processed_time,
        [](const TimeMapping & entry, int64_t time) {
            return entry.processed_time < time;
        }
    );
    if (upper->processed_time == processed_time) {
        return upper->original_time;
    }

    const auto lower = upper - 1;
    const int64_t processed_difference = upper->processed_time - lower->processed_time;
    if (processed_difference == 0) {
        return lower->original_time;
    }
    const int64_t original_difference = upper->original_time - lower->original_time;
    const int64_t offset = processed_time - lower->processed_time;
    return lower->original_time + (offset * original_difference) / processed_difference;
}

struct TokenView {
    std::string text;
    int64_t start = -1;
    int64_t end = -1;
    int id = 0;
    float probability = 0.0f;
};

struct SegmentView {
    int64_t processed_start = 0;
    int64_t processed_end = 0;
    // The stretch of prepared audio this text was decoded from, in centiseconds.
    // Unset (-1) when the segment can't be placed in a decoded window.
    int64_t window_start = -1;
    int64_t window_end = -1;
    // The first words heard in the window when speech at its start is missing
    // from the text.
    std::vector<std::string> skipped_opening;
    std::string text;
    std::vector<TokenView> tokens;
};

// One decoded window is 30 s of audio. Without timestamps whisper.cpp completes
// each window as a single segment whose end time is the window start plus that
// fixed span, which locates the window the segment came from.
constexpr int64_t kWindowCentiseconds = 100 * WHISPER_CHUNK_SIZE;
constexpr int kSamplesPerCentisecond = WHISPER_SAMPLE_RATE / 100;
// whisper.cpp stops when no more than this much audio is left.
constexpr int64_t kMinimumSeekStep = 10;
// whisper.cpp's default limit (max_initial_ts) on the first timestamp of a window.
constexpr int64_t kMaximumTextDelay = 100;
// The most audio that may lie between the end of one window's text and the next
// window, or the end of the recording, before it is decoded by itself.
constexpr int64_t kMaximumUnwrittenAudio = 100;

int64_t window_limit_for(size_t sample_count) {
    return static_cast<int64_t>(sample_count) / kSamplesPerCentisecond;
}

// Without timestamps whisper.cpp advances a whole window even when the decoder
// stopped early, and the speech it had not written is lost. With them it
// resumes where the text stopped. A recording that fits one window has nothing
// to resume, so it keeps the plain decode.
bool needs_timestamps(size_t sample_count) {
    return window_limit_for(sample_count) > kWindowCentiseconds + kMinimumSeekStep;
}

std::vector<SegmentView> collect_segments(whisper_context * context, whisper_state * state) {
    std::vector<SegmentView> segments;
    const whisper_token first_timestamp = whisper_token_beg(context);
    const int segment_count = whisper_full_n_segments_from_state(state);
    segments.reserve(static_cast<size_t>(std::max(segment_count, 0)));
    for (int segment_index = 0; segment_index < segment_count; ++segment_index) {
        SegmentView segment;
        segment.processed_start = whisper_full_get_segment_t0_from_state(state, segment_index);
        segment.processed_end = whisper_full_get_segment_t1_from_state(state, segment_index);
        const char * text = whisper_full_get_segment_text_from_state(state, segment_index);
        if (text != nullptr) {
            segment.text.assign(text);
        }
        const int token_count = whisper_full_n_tokens_from_state(state, segment_index);
        segment.tokens.reserve(static_cast<size_t>(std::max(token_count, 0)));
        for (int token_index = 0; token_index < token_count; ++token_index) {
            const whisper_token_data token = whisper_full_get_token_data_from_state(
                state,
                segment_index,
                token_index
            );
            // A timestamp is not text and must not count towards confidence.
            if (token.id >= first_timestamp) {
                continue;
            }
            TokenView view;
            const char * token_text = whisper_token_to_str(context, token.id);
            if (token_text != nullptr) {
                view.text.assign(token_text);
            }
            view.start = token.t0;
            view.end = token.t1;
            view.id = token.id;
            view.probability = token.p;
            segment.tokens.push_back(std::move(view));
        }
        segments.push_back(std::move(segment));
    }
    return segments;
}

void locate_fixed_windows(std::vector<SegmentView> & segments, int64_t window_limit) {
    for (SegmentView & segment : segments) {
        const int64_t start = segment.processed_end - kWindowCentiseconds;
        if (start >= 0 && (start % kWindowCentiseconds) == 0 && start < window_limit) {
            segment.window_start = start;
            segment.window_end = start + kWindowCentiseconds;
        }
    }
}

// Whether the window that `state` still holds encoded starts with speech its
// text doesn't have. Decodes the first few words again with no text in front of
// the audio, which is what makes the decoder skip them. The audio is encoded
// already, and most windows agree within a few tokens. The end of the text is
// never an answer: a window can start on the last words of the sentence before,
// and its own text shows that more speech follows.
bool window_skips_opening(
    whisper_context * context,
    whisper_state * state,
    const whisper_full_params & parameters,
    const std::vector<std::string> & window,
    const std::vector<std::string> & previous,
    std::vector<std::string> & heard
) {
    heard.clear();
    if (window.empty() || std::any_of(window.begin(), window.end(), steno::runs_words_together)) {
        return false;
    }
    std::vector<whisper_token> tokens{whisper_token_sot(context)};
    if (whisper_is_multilingual(context) != 0) {
        const int language = std::strcmp(parameters.language, "auto") == 0
            ? whisper_full_lang_id_from_state(state)
            : whisper_lang_id(parameters.language);
        if (language < 0) {
            return false;
        }
        tokens.push_back(whisper_token_lang(context, language));
        tokens.push_back(whisper_token_transcribe(context));
    }
    tokens.push_back(whisper_token_not(context));

    const int end_of_text = whisper_token_eot(context);
    const size_t vocabulary_size = static_cast<size_t>(whisper_n_vocab(context));
    int past = 0;
    int decoded = 0;
    std::string text;
    while (decoded < steno::kMaximumOpeningTokens) {
        if (parameters.abort_callback != nullptr
            && parameters.abort_callback(parameters.abort_callback_user_data)) {
            return false;
        }
        if (whisper_decode_with_state(
                context, state, tokens.data(), static_cast<int>(tokens.size()), past, parameters.n_threads
            ) != 0) {
            return false;
        }
        const float * row = whisper_get_logits_from_state(state) + (tokens.size() - 1) * vocabulary_size;
        past += static_cast<int>(tokens.size());
        const int next = static_cast<int>(std::max_element(row, row + end_of_text) - row);
        ++decoded;
        text += whisper_token_to_str(context, next);
        heard = steno::comparison_words(text);
        // The last word may still be growing.
        if (!heard.empty()) {
            heard.pop_back();
        }
        if (steno::locate_opening(heard, window).found) {
            break;
        }
        tokens.assign(1, next);
    }
    // "[silence]" and the like describe a sound.
    return text.find_first_of("[(") == std::string::npos && steno::skips_opening(heard, window, previous);
}

// What decode_windows learns while whisper.cpp decodes a long recording.
struct TimedWindows {
    const whisper_full_params * parameters = nullptr;
    // The number of segments that existed when each window began.
    std::vector<int> first_segments;
    std::vector<std::vector<std::string>> skipped_openings;
    std::vector<std::string> previous;

    // Checks the window decoded last, which `state` still holds encoded.
    void finish_window(whisper_context * context, whisper_state * state) {
        if (skipped_openings.size() == first_segments.size()) {
            return;
        }
        std::string text;
        const int count = whisper_full_n_segments_from_state(state);
        for (int index = first_segments.back(); index < count; ++index) {
            const char * part = whisper_full_get_segment_text_from_state(state, index);
            text += part == nullptr ? "" : part;
        }
        std::vector<std::string> words = steno::comparison_words(text);
        std::vector<std::string> heard;
        if (!window_skips_opening(context, state, *parameters, words, previous, heard)) {
            heard.clear();
        }
        skipped_openings.push_back(std::move(heard));
        previous = std::move(words);
    }
};

// A decode with timestamps splits each window into several segments and starts
// the next window where the last one's text ended. The checks below judge whole
// windows, so join the segments of each window.
std::vector<SegmentView> join_timed_windows(
    whisper_context * context,
    whisper_state * state,
    const TimedWindows & timed,
    int64_t window_limit
) {
    const std::vector<int> & first_segments = timed.first_segments;
    std::vector<SegmentView> parts = collect_segments(context, state);
    std::vector<SegmentView> windows;
    for (size_t index = 0; index < first_segments.size(); ++index) {
        const size_t first = static_cast<size_t>(first_segments[index]);
        const size_t last = index + 1 < first_segments.size()
            ? static_cast<size_t>(first_segments[index + 1])
            : parts.size();
        if (first >= last || last > parts.size()) {
            continue;
        }
        SegmentView window = std::move(parts[first]);
        window.skipped_opening = timed.skipped_openings[index];
        // whisper.cpp doesn't report where a window began, only where its text
        // starts, which is at most kMaximumTextDelay later. The window itself
        // began where the one before it stopped: at the end of its text, or a
        // whole window on.
        window.window_start = window.processed_start;
        int64_t reached = 0;
        if (!windows.empty()) {
            const SegmentView & previous = windows.back();
            reached = window.processed_start - previous.window_start >= kWindowCentiseconds
                ? previous.window_end
                : previous.processed_end;
        }
        const int64_t delay = window.processed_start - reached;
        if (delay >= 0 && delay <= kMaximumTextDelay) {
            window.window_start = reached;
        }
        window.window_end = std::min(window.window_start + kWindowCentiseconds, window_limit);
        for (size_t part = first + 1; part < last; ++part) {
            window.processed_end = parts[part].processed_end;
            window.text += parts[part].text;
            std::move(parts[part].tokens.begin(), parts[part].tokens.end(), std::back_inserter(window.tokens));
        }
        if (!windows.empty()) {
            windows.back().window_end = std::min(windows.back().window_end, window.window_start);
        }
        windows.push_back(std::move(window));
    }
    return windows;
}

// Decodes prepared audio into one segment per decoded window.
bool decode_windows(
    whisper_context * context,
    whisper_state * state,
    whisper_full_params parameters,
    const float * samples,
    size_t sample_count,
    std::vector<SegmentView> & segments
) {
    TimedWindows timed;
    timed.parameters = &parameters;
    parameters.no_timestamps = !needs_timestamps(sample_count);
    if (!parameters.no_timestamps) {
        parameters.encoder_begin_callback = [](whisper_context * active, whisper_state * window, void * user_data) {
            TimedWindows & windows = *static_cast<TimedWindows *>(user_data);
            windows.finish_window(active, window);
            windows.first_segments.push_back(whisper_full_n_segments_from_state(window));
            return true;
        };
        parameters.encoder_begin_callback_user_data = &timed;
    }
    if (whisper_full_with_state(context, state, parameters, samples, static_cast<int>(sample_count)) != 0) {
        return false;
    }
    const int64_t window_limit = window_limit_for(sample_count);
    if (parameters.no_timestamps) {
        segments = collect_segments(context, state);
        locate_fixed_windows(segments, window_limit);
    } else {
        timed.finish_window(context, state);
        segments = join_timed_windows(context, state, timed, window_limit);
    }
    return true;
}

// The acoustic support of one scored hypothesis, as reported in the rich
// output. Suspect words are listed in order of first appearance with the
// summed support of their first occurrence; the other words contribute one
// mean over their tokens.
struct SupportSummary {
    bool present = false;
    int words = 0;
    int other_tokens = 0;
    double other_support = 0.0;
    std::vector<steno::WordSupport> suspect_words;
};

SupportSummary summarize_support(const steno::SupportScores & scores) {
    SupportSummary summary;
    summary.present = true;
    summary.words = static_cast<int>(scores.words.size());
    summary.other_tokens = scores.other_word_tokens;
    summary.other_support = scores.other_word_support;
    summary.suspect_words = scores.suspect_words;
    return summary;
}

struct WindowVerification {
    int64_t seek = 0;
    const char * decision = "accepted";
    int tier = 1;
    int prompted_words = 0;
    int prompt_free_words = 0;
    SupportSummary prompted;    // P: the prompted window
    SupportSummary vocabulary;  // V: the vocabulary-only retry, when scored
    SupportSummary prompt_free; // N: the prompt-free decode, when scored
};

struct VerificationReport {
    bool triggered = false;
    std::vector<WindowVerification> windows;
};

void append_json_number(std::ostringstream & output, double value) {
    if (std::isfinite(value)) {
        output << value;
    } else {
        output << "null";
    }
}

void append_support_json(std::ostringstream & output, const SupportSummary & summary) {
    if (!summary.present) {
        output << "null";
        return;
    }
    output << "{\"words\":" << summary.words
           << ",\"otherTokens\":" << summary.other_tokens
           << ",\"otherSupport\":";
    if (summary.other_tokens > 0) {
        append_json_number(output, summary.other_support);
    } else {
        output << "null";
    }
    output << ",\"suspect\":[";
    for (size_t index = 0; index < summary.suspect_words.size(); ++index) {
        if (index > 0) {
            output << ',';
        }
        const steno::WordSupport & word = summary.suspect_words[index];
        output << "{\"word\":\"" << json_escape(word.word.c_str())
               << "\",\"group\":\"" << (word.group == steno::WordGroup::Label ? "label" : "vocabulary")
               << "\",\"occurrences\":" << word.occurrences
               << ",\"first\":";
        append_json_number(output, word.first_occurrence_support);
        output << '}';
    }
    output << "]}";
}

std::string verification_json(const VerificationReport & report) {
    std::ostringstream output;
    output << "{\"triggered\":" << (report.triggered ? "true" : "false") << ",\"windows\":[";
    for (size_t index = 0; index < report.windows.size(); ++index) {
        if (index > 0) {
            output << ',';
        }
        const WindowVerification & window = report.windows[index];
        output << "{\"seek\":" << window.seek
               << ",\"decision\":\"" << window.decision
               << "\",\"tier\":" << window.tier
               << ",\"wordsP\":" << window.prompted_words
               << ",\"wordsN\":" << window.prompt_free_words
               << ",\"P\":";
        append_support_json(output, window.prompted);
        output << ",\"V\":";
        append_support_json(output, window.vocabulary);
        output << ",\"N\":";
        append_support_json(output, window.prompt_free);
        output << '}';
    }
    output << "]}";
    return output.str();
}

std::string transcript_json(
    const std::vector<SegmentView> & segments,
    const std::vector<TimeMapping> & time_mapping,
    const VerificationReport * verification
) {
    std::ostringstream output;
    output << "{\"transcription\":[";
    for (size_t segment_index = 0; segment_index < segments.size(); ++segment_index) {
        if (segment_index > 0) {
            output << ',';
        }
        const SegmentView & segment = segments[segment_index];
        const int64_t segment_start = map_processed_to_original_time(segment.processed_start, time_mapping);
        int64_t segment_end = map_processed_to_original_time(segment.processed_end, time_mapping);
        if (!time_mapping.empty() && segment_end - segment_start < 10) {
            segment_end = segment_start + 10;
        }
        output << "{\"offsets\":{\"from\":" << segment_start * 10
               << ",\"to\":" << segment_end * 10
               << "},\"text\":\""
               << json_escape(segment.text.c_str())
               << "\",\"tokens\":[";

        for (size_t token_index = 0; token_index < segment.tokens.size(); ++token_index) {
            if (token_index > 0) {
                output << ',';
            }
            const TokenView & token = segment.tokens[token_index];
            output << "{\"text\":\"" << json_escape(token.text.c_str()) << "\"";
            if (token.start > -1 && token.end > -1) {
                output << ",\"offsets\":{\"from\":" << token.start * 10
                       << ",\"to\":" << token.end * 10 << '}';
            }
            output << ",\"id\":" << token.id << ",\"p\":" << token.probability << '}';
        }
        output << "]}";
    }
    output << ']';
    // A decode that used no prompt, or whose text repeated no prompt label,
    // emits exactly the payload the previous runtime emitted.
    if (verification != nullptr) {
        output << ",\"verification\":" << verification_json(*verification);
    }
    output << '}';
    return output.str();
}

bool prepare_vad_audio(
    whisper_vad_context * vad_context,
    const whisper_vad_params & parameters,
    const std::vector<float> & input,
    PreparedAudio & prepared
) {
    // The pinned VAD implementation can return a partial or stale probability
    // vector after a compute error. Its typed error callback remains observable
    // even when it reports success. Inference is serialized in this helper;
    // count errors from backend worker threads as well as the calling thread.
    const uint64_t error_epoch = g_backend_error_epoch.load(std::memory_order_relaxed);
    std::unique_ptr<whisper_vad_segments, decltype(&whisper_vad_free_segments)> segments(
        whisper_vad_segments_from_samples(
            vad_context,
            parameters,
            input.data(),
            static_cast<int>(input.size())
        ),
        &whisper_vad_free_segments
    );
    if (segments == nullptr
        || g_backend_error_epoch.load(std::memory_order_relaxed) != error_epoch) {
        prepared = PreparedAudio{};
        return false;
    }

    int segment_count = whisper_vad_segments_n_segments(segments.get());
    if (segment_count == 0) {
        prepared.samples.clear();
        prepared.time_mapping.clear();
        prepared.speech_detected = false;
        return true;
    }

    struct Segment {
        int64_t start = 0;
        int64_t end = 0;
    };
    std::vector<Segment> detected;
    detected.reserve(static_cast<size_t>(segment_count));
    for (int index = 0; index < segment_count; ++index) {
        detected.push_back({
            static_cast<int64_t>(whisper_vad_segments_get_segment_t0(segments.get(), index)),
            static_cast<int64_t>(whisper_vad_segments_get_segment_t1(segments.get(), index)),
        });
    }

    // An opening word before a short pause can be under the speech limit. The
    // limit alone still decides whether a recording holds speech; once it does,
    // also keep one shorter stretch that ends up to 300 ms before that speech.
    constexpr int opening_speech_ms = 100;
    if (parameters.min_speech_duration_ms > opening_speech_ms) {
        const int64_t reach = (300 - 2 * parameters.speech_pad_ms) / 10;
        whisper_vad_params opening_parameters = parameters;
        opening_parameters.min_speech_duration_ms = opening_speech_ms;
        std::unique_ptr<whisper_vad_segments, decltype(&whisper_vad_free_segments)> shorter(
            whisper_vad_segments_from_probs(vad_context, opening_parameters),
            &whisper_vad_free_segments
        );
        const int64_t speech_start = detected.front().start;
        for (int index = shorter ? whisper_vad_segments_n_segments(shorter.get()) - 1 : -1; index >= 0; --index) {
            const auto start = static_cast<int64_t>(whisper_vad_segments_get_segment_t0(shorter.get(), index));
            const auto end = static_cast<int64_t>(whisper_vad_segments_get_segment_t1(shorter.get(), index));
            if (start >= speech_start) {
                continue;
            }
            if (end >= speech_start) {
                detected.front().start = start;
            } else if (speech_start - end <= reach) {
                detected.insert(detected.begin(), {start, end});
            }
            break;
        }
        segment_count = static_cast<int>(detected.size());
    }

    const int sample_count = static_cast<int>(input.size());
    const int overlap_samples = static_cast<int>(parameters.samples_overlap * WHISPER_SAMPLE_RATE);
    int filtered_sample_count = 0;
    for (int index = 0; index < segment_count; ++index) {
        const int start = centiseconds_to_samples(detected[index].start);
        int end = centiseconds_to_samples(detected[index].end);
        if (index < segment_count - 1) {
            end += overlap_samples;
        }
        end = std::min(end, sample_count - 1);
        filtered_sample_count += end - start;
    }

    const int silence_samples = static_cast<int>(0.1 * WHISPER_SAMPLE_RATE);
    const int total_silence_samples = segment_count > 1
        ? (segment_count - 1) * silence_samples
        : 0;
    prepared.samples.resize(static_cast<size_t>(filtered_sample_count + total_silence_samples));
    prepared.time_mapping.clear();
    prepared.time_mapping.reserve(static_cast<size_t>(segment_count) * 4);
    prepared.speech_detected = true;

    int offset = 0;
    for (int index = 0; index < segment_count; ++index) {
        int start = centiseconds_to_samples(detected[index].start);
        int end = centiseconds_to_samples(detected[index].end);
        if (index < segment_count - 1) {
            end += overlap_samples;
        }
        start = std::min(start, sample_count - 1);
        end = std::min(end, sample_count - 1);
        const int length = end - start;
        if (length <= 0) {
            continue;
        }

        const int64_t vad_start = samples_to_centiseconds(offset);
        const int64_t vad_end = samples_to_centiseconds(offset + length);
        prepared.time_mapping.push_back({vad_start, detected[index].start});
        prepared.time_mapping.push_back({vad_end, detected[index].end});

        constexpr int64_t minimum_segment_length = 100;
        constexpr int64_t point_interval = 20;
        if (vad_end - vad_start > minimum_segment_length) {
            const int64_t duration = vad_end - vad_start;
            const int point_count = static_cast<int>(duration / point_interval) - 1;
            for (int point = 1; point <= point_count; ++point) {
                const int64_t vad_time = vad_start + point * point_interval;
                if (vad_time >= vad_end) {
                    continue;
                }
                const int64_t vad_elapsed = vad_time - vad_start;
                const int64_t vad_total = vad_end - vad_start;
                const int64_t original_total = detected[index].end - detected[index].start;
                const int64_t original_time = detected[index].start
                    + (vad_elapsed * original_total) / vad_total;
                prepared.time_mapping.push_back({vad_time, original_time});
            }
        }

        std::memcpy(
            prepared.samples.data() + offset,
            input.data() + start,
            static_cast<size_t>(length) * sizeof(float)
        );
        offset += length;

        if (index < segment_count - 1) {
            const int64_t silence_start = samples_to_centiseconds(offset);
            const int64_t silence_end = samples_to_centiseconds(offset + silence_samples);
            prepared.time_mapping.push_back({silence_start, detected[index].end});
            prepared.time_mapping.push_back({silence_end, detected[index + 1].start});
            std::memset(
                prepared.samples.data() + offset,
                0,
                static_cast<size_t>(silence_samples) * sizeof(float)
            );
            offset += silence_samples;
        }
    }

    prepared.samples.resize(static_cast<size_t>(offset));
    std::sort(
        prepared.time_mapping.begin(),
        prepared.time_mapping.end(),
        [](const TimeMapping & lhs, const TimeMapping & rhs) {
            return lhs.processed_time < rhs.processed_time;
        }
    );
    const auto unique_end = std::unique(
        prepared.time_mapping.begin(),
        prepared.time_mapping.end(),
        [](const TimeMapping & lhs, const TimeMapping & rhs) {
            return lhs.processed_time == rhs.processed_time;
        }
    );
    prepared.time_mapping.erase(unique_end, prepared.time_mapping.end());
    return true;
}

bool verification_reencodes_every_window() {
    const char * value = std::getenv("STENO_RUNTIME_VERIFICATION_REENCODE");
    return value != nullptr && std::strcmp(value, "1") == 0;
}

const SegmentView * segment_for_seek(const std::vector<SegmentView> & segments, int64_t seek) {
    for (const SegmentView & segment : segments) {
        if (segment.window_start == seek) {
            return &segment;
        }
    }
    return nullptr;
}

// Reject prompt-conditioned windows that the audio does not support.
//
// The prompted result is produced by the unchanged decode path. Verification
// then measures, per window that repeats prompt text, whether the audio
// supports the first occurrence of each repeated prompt word and, when a word
// occurs more than once, whether a prompt-free decode of the same audio
// corroborates the repetition (see steno_prompt_verification.h). A rejected
// final window is replaced by a vocabulary-only retry when that retry is
// supported, else by the prompt-free decode when that is supported, else it is
// dropped. Previews skip the vocabulary retry.
//
// Returning false leaves `segments` untouched, so a verification failure keeps
// the prompted result rather than degrading it.
bool verify_prompted_segments(
    whisper_context * context,
    whisper_state * prompted_state,
    const whisper_full_params & prompted_parameters,
    const RequestConfiguration & request,
    const std::vector<float> & samples,
    bool is_preview,
    std::atomic<bool> * abort_requested,
    std::vector<SegmentView> & segments,
    VerificationReport & report
) {
    if (request.prompt.empty() || segments.empty() || samples.empty()) {
        return true;
    }
    const std::vector<std::string> terms = steno::vocabulary_terms(request.vocabulary_prompt);
    const std::vector<std::string> labels = steno::label_words(request.prompt, terms);
    if (labels.empty() && terms.empty()) {
        return true;
    }

    struct Pending {
        size_t segment_index = 0;
        int64_t seek = 0;
        int64_t end = 0;
        size_t window_index = 0;
        steno::SupportScores prompted;
        bool scored = false;
        bool needs_prompt_free = false;
    };
    std::vector<Pending> pending;
    for (size_t index = 0; index < segments.size(); ++index) {
        if (segments[index].window_start < 0) {
            continue;
        }
        if (steno::triggers_verification(segments[index].text, labels, terms)) {
            Pending entry;
            entry.segment_index = index;
            entry.seek = segments[index].window_start;
            entry.end = segments[index].window_end;
            pending.push_back(entry);
        }
    }
    if (pending.empty()) {
        return true;
    }

    // whisper_full_with_state encodes every window whose seek leaves more than
    // its minimum step before the end of the mel, whether or not that window
    // produced a segment. The cross-attention state it leaves behind therefore
    // belongs to the last such window, which is derived from the mel length
    // rather than from the segments (a trailing window can emit no text).
    // Timed windows have no fixed spacing, so those are always encoded again.
    const bool timed_windows = !is_preview && needs_timestamps(samples.size());
    const int64_t mel_length = whisper_n_len_from_state(prompted_state);
    int64_t last_encoded_seek = -1;
    if (mel_length > kMinimumSeekStep) {
        last_encoded_seek = ((mel_length - kMinimumSeekStep - 1) / kWindowCentiseconds) * kWindowCentiseconds;
    }

    int language_id = -1;
    if (request.language == "auto") {
        language_id = whisper_full_lang_id_from_state(prompted_state);
    } else {
        language_id = whisper_lang_id(request.language.c_str());
    }
    if (whisper_is_multilingual(context) != 0 && language_id < 0) {
        return false;
    }
    const int blank_token = steno::blank_token_id(context);
    whisper_state * silent_state = g_silent_reference.state_for(context, request.threads);
    if (silent_state == nullptr) {
        return false;
    }
    static const bool forces_reencode = verification_reencodes_every_window();

    // whisper_full_with_state leaves the cross-attention state at the last
    // window it decoded, so a single-window result needs no re-encoding.
    bool encoder_positioned = !forces_reencode && !timed_windows && last_encoded_seek >= 0;
    int64_t encoded_seek = last_encoded_seek;
    const auto ensure_encoded = [&](int64_t seek) {
        if (encoder_positioned && encoded_seek == seek) {
            return true;
        }
        // A mel frame is one centisecond, so the window seek is the mel offset.
        if (whisper_encode_with_state(
                context,
                prompted_state,
                static_cast<int>(seek),
                request.threads
            ) != 0) {
            encoder_positioned = false;
            return false;
        }
        encoded_seek = seek;
        encoder_positioned = true;
        return true;
    };
    const auto score = [&](int64_t seek, const std::string & text, steno::SupportScores & scores) {
        return ensure_encoded(seek)
            && steno::score_hypothesis_support(
                context,
                prompted_state,
                silent_state,
                language_id,
                request.threads,
                blank_token,
                text,
                labels,
                terms,
                scores,
                abort_requested
            );
    };

    report.triggered = true;
    report.windows.reserve(pending.size());
    bool any_prompt_free = false;
    for (Pending & entry : pending) {
        WindowVerification window;
        window.seek = entry.seek;
        window.prompted_words = steno::alphabetic_word_count(segments[entry.segment_index].text);
        if (score(entry.seek, segments[entry.segment_index].text, entry.prompted)) {
            entry.scored = true;
            window.prompted = summarize_support(entry.prompted);
            // A window whose suspect words are unsupported needs an alternative;
            // one that repeats a suspect word needs the prompt-free decode to
            // corroborate the repetition. Both need the prompt-free decode.
            entry.needs_prompt_free = !steno::suspect_words_supported(entry.prompted)
                || steno::repeats_suspect_word(entry.prompted);
            if (!entry.needs_prompt_free) {
                window.decision = "accepted";
                window.tier = 1;
            }
        } else {
            // Unscorable window: keep the prompted text and record that no
            // verification tier ran for it.
            window.decision = "unscorable";
            window.tier = 0;
        }
        any_prompt_free = any_prompt_free || entry.needs_prompt_free;
        entry.window_index = report.windows.size();
        report.windows.push_back(window);
    }
    if (!any_prompt_free) {
        return true;
    }
    if (abort_requested != nullptr && abort_requested->load(std::memory_order_relaxed)) {
        return false;
    }

    // Decodes the same audio with another prompt. Fixed windows line up between
    // decodes, so one decode of the recording serves them all. Timed windows
    // don't, so each is decoded by itself from its own audio.
    const auto decode_alternative = [&](
        const char * prompt,
        const Pending & entry,
        std::vector<SegmentView> & alternatives
    ) {
        whisper_full_params alternative_parameters = prompted_parameters;
        alternative_parameters.initial_prompt = prompt;
        alternative_parameters.no_timestamps = true;
        const size_t start = timed_windows ? static_cast<size_t>(entry.seek) * kSamplesPerCentisecond : 0;
        const size_t end = timed_windows
            ? std::min(samples.size(), static_cast<size_t>(entry.end) * kSamplesPerCentisecond)
            : samples.size();
        std::unique_ptr<whisper_state, decltype(&whisper_free_state)> alternative_state(
            whisper_init_state(context),
            &whisper_free_state
        );
        if (start >= end || alternative_state == nullptr
            || whisper_full_with_state(
                context,
                alternative_state.get(),
                alternative_parameters,
                samples.data() + start,
                static_cast<int>(end - start)
            ) != 0) {
            return false;
        }
        std::vector<SegmentView> decoded = collect_segments(context, alternative_state.get());
        if (!timed_windows) {
            locate_fixed_windows(decoded, window_limit_for(samples.size()));
            alternatives = std::move(decoded);
            return true;
        }
        // The window's audio fits one window, so it decodes to at most one segment.
        if (!decoded.empty()) {
            SegmentView alternative = std::move(decoded.front());
            alternative.window_start = entry.seek;
            alternative.window_end = entry.end;
            alternative.processed_start = entry.seek;
            alternative.processed_end = entry.end;
            for (TokenView & token : alternative.tokens) {
                token.start += token.start >= 0 ? entry.seek : 0;
                token.end += token.end >= 0 ? entry.seek : 0;
            }
            alternatives.push_back(std::move(alternative));
        }
        return true;
    };

    std::vector<SegmentView> prompt_free;
    for (const Pending & entry : pending) {
        if (entry.needs_prompt_free && !decode_alternative(nullptr, entry, prompt_free)) {
            return false;
        }
        if (entry.needs_prompt_free && !timed_windows) {
            break;
        }
    }

    std::vector<SegmentView> vocabulary_segments;
    bool vocabulary_decoded = false;
    std::vector<size_t> dropped_segments;

    for (const Pending & entry : pending) {
        if (!entry.needs_prompt_free) {
            continue;
        }
        WindowVerification & window = report.windows[entry.window_index];
        const SegmentView * alternative = segment_for_seek(prompt_free, entry.seek);
        const std::string alternative_text = alternative == nullptr ? std::string() : alternative->text;
        const std::vector<std::string> prompt_free_words =
            steno::alphabetic_words(alternative_text, labels, terms);
        window.prompt_free_words = static_cast<int>(prompt_free_words.size());

        if (steno::prompted_window_supported(entry.prompted, prompt_free_words)) {
            window.decision = "accepted";
            window.tier = 1;
            continue;
        }

        if (steno::attempts_vocabulary_retry(is_preview, !request.vocabulary_prompt.empty())) {
            if (timed_windows || !vocabulary_decoded) {
                vocabulary_decoded = true;
                if (abort_requested == nullptr
                    || !abort_requested->load(std::memory_order_relaxed)) {
                    // A retry that fails leaves the other alternatives in place.
                    (void) decode_alternative(request.vocabulary_prompt.c_str(), entry, vocabulary_segments);
                }
            }
            const SegmentView * retried = segment_for_seek(vocabulary_segments, entry.seek);
            // A retry that spells the rejected window's words carries the
            // same verdict and is not rescored.
            if (retried != nullptr && !retried->text.empty()
                && !steno::same_alphabetic_words(retried->text, segments[entry.segment_index].text)) {
                steno::SupportScores retried_scores;
                if (score(entry.seek, retried->text, retried_scores)) {
                    window.vocabulary = summarize_support(retried_scores);
                    if (steno::replacement_supported(retried_scores, prompt_free_words)) {
                        segments[entry.segment_index] = *retried;
                        window.decision = "accepted_vocabulary";
                        window.tier = 2;
                        continue;
                    }
                }
            }
        }

        // The prompt-free decode replaces the window only when the audio
        // supports it too; an unsupported alternative would trade one
        // fabrication for another.
        bool prompt_free_supported = false;
        if (alternative != nullptr && !alternative_text.empty()
            && !steno::same_alphabetic_words(alternative_text, segments[entry.segment_index].text)) {
            steno::SupportScores alternative_scores;
            if (score(entry.seek, alternative_text, alternative_scores)) {
                window.prompt_free = summarize_support(alternative_scores);
                prompt_free_supported = steno::replacement_supported(alternative_scores, prompt_free_words);
            }
        }
        // Counting words needs text with spaces. A preview is replaced soon
        // anyway, so nothing extra is let through there.
        if (!prompt_free_supported && !is_preview
            && !steno::runs_words_together(alternative_text)
            && !steno::runs_words_together(segments[entry.segment_index].text)
            && steno::stands_without_prompt_free(entry.prompted, prompt_free_words)) {
            window.decision = "accepted";
            window.tier = 1;
            continue;
        }
        if (!prompt_free_supported || (is_preview && !steno::kPreviewSubstitutesPromptFreeText)) {
            window.decision = "dropped";
            window.tier = 0;
            dropped_segments.push_back(entry.segment_index);
            continue;
        }
        segments[entry.segment_index] = *alternative;
        window.decision = "replaced";
        window.tier = 0;
    }

    std::sort(
        dropped_segments.begin(),
        dropped_segments.end(),
        [](size_t lhs, size_t rhs) { return lhs > rhs; }
    );
    for (size_t index : dropped_segments) {
        segments.erase(segments.begin() + static_cast<std::ptrdiff_t>(index));
    }
    return true;
}

// Recovery decodes a defective window in pieces of at most this length, cut at
// the quietest 100 ms of each piece's second half. A shorter piece gives a
// repetition loop or an early end less audio to lose, and starting at a pause
// keeps the decoder from dropping a sentence cut in half.
constexpr size_t kRecoveryPieceSamples = 10U * WHISPER_SAMPLE_RATE;
constexpr size_t kRecoveryEnergyFrameSamples = WHISPER_SAMPLE_RATE / 10;
constexpr size_t kRecoveryMinimumTailSamples = 2U * WHISPER_SAMPLE_RATE;
// The text that conditions each piece: the end of the text decoded just
// before it, at most this many bytes, starting at a word.
constexpr size_t kRecoveryContextBytes = 200;

std::string recovery_context(const std::string & text) {
    if (text.size() <= kRecoveryContextBytes) {
        return text;
    }
    size_t start = text.size() - kRecoveryContextBytes;
    const size_t space = text.find(' ', start);
    if (space != std::string::npos) {
        return text.substr(space + 1);
    }
    // No word boundary: start at a whole UTF-8 character instead.
    while (start < text.size() && (static_cast<unsigned char>(text[start]) & 0xC0) == 0x80) {
        ++start;
    }
    return text.substr(start);
}

// Decodes one stretch of the prepared audio on its own and appends its text and
// tokens, timed from the start of the recording.
bool decode_span(
    whisper_context * context,
    whisper_state * state,
    const whisper_full_params & parameters,
    const std::vector<float> & samples,
    size_t start,
    size_t end,
    std::string & text,
    std::vector<TokenView> & tokens
) {
    if (whisper_full_with_state(
            context, state, parameters, samples.data() + start, static_cast<int>(end - start)
        ) != 0) {
        return false;
    }
    const int64_t offset = static_cast<int64_t>(start / kSamplesPerCentisecond);
    for (SegmentView & part : collect_segments(context, state)) {
        text += part.text;
        for (TokenView & token : part.tokens) {
            if (token.start >= 0) {
                token.start += offset;
            }
            if (token.end >= 0) {
                token.end += offset;
            }
            tokens.push_back(std::move(token));
        }
    }
    return true;
}

// Drops the end-of-text token, which has a name but is not part of the text.
void drop_special_tokens(whisper_context * context, std::vector<TokenView> & tokens) {
    tokens.erase(
        std::remove_if(tokens.begin(), tokens.end(), [&](const TokenView & token) {
            return token.id >= whisper_token_eot(context);
        }),
        tokens.end()
    );
}

// How much better the audio `state` holds encoded explains the text than
// silence does. The decoder is sure of itself when it writes "Thanks for
// watching!" on a quiet stretch, so its own confidence can't tell invented text
// from speech, but silence explains such text just as well. Returns false when
// the text can't be scored.
bool score_against_silence(
    whisper_context * context,
    whisper_state * state,
    const whisper_full_params & parameters,
    std::atomic<bool> * abort_requested,
    const std::string & text,
    steno::SupportScores & scores
) {
    // The first use encodes the silence, which takes as long as a window.
    const auto cancelled = [&] {
        return abort_requested != nullptr && abort_requested->load(std::memory_order_relaxed);
    };
    whisper_state * silent = cancelled() ? nullptr : g_silent_reference.state_for(context, parameters.n_threads);
    const int language = std::strcmp(parameters.language, "auto") == 0
        ? whisper_full_lang_id_from_state(state)
        : whisper_lang_id(parameters.language);
    return silent != nullptr && !cancelled()
        && steno::score_hypothesis_support(
            context, state, silent, language, parameters.n_threads, steno::blank_token_id(context), text, {}, {},
            scores, abort_requested);
}

// Whether words may be added to a recording: the audio must support them as
// well as it must support any replacement text.
bool may_add(
    whisper_context * context,
    whisper_state * state,
    const whisper_full_params & parameters,
    std::atomic<bool> * abort_requested,
    const std::string & text
) {
    steno::SupportScores scores;
    return score_against_silence(context, state, parameters, abort_requested, text, scores)
        && scores.other_word_tokens > 0 && steno::replacement_supported(scores, {});
}

// The number of tokens before the word at `position`.
size_t tokens_before_word(const std::vector<TokenView> & tokens, size_t position) {
    std::string text;
    for (size_t index = 0; index < tokens.size(); ++index) {
        text += tokens[index].text;
        if (steno::comparison_words(text).size() > position) {
            return index;
        }
    }
    return tokens.size();
}

// Gives text that skipped its opening the words a new decode of the same audio
// found. The words before the text's own opening are put in front of it, and
// the text keeps every word it had. When the new decode doesn't reach that
// opening, it replaces the text only if the text after it holds the rest, or
// goes in front of the text if they share no speech. `confirmation` is another
// decode of the same audio, or empty. `supported` judges the new words last.
template <typename Supported>
bool restore_opening(
    whisper_context * context,
    std::string & text,
    std::vector<TokenView> & tokens,
    std::vector<TokenView> recovered,
    const std::vector<std::string> & previous,
    const std::vector<std::string> & following,
    const std::vector<std::string> & confirmation,
    const Supported & supported
) {
    drop_special_tokens(context, recovered);
    const auto joined = [](const std::vector<TokenView> & parts) {
        std::string whole;
        for (const TokenView & part : parts) {
            whole += part.text;
        }
        return whole;
    };
    const std::vector<std::string> original = steno::comparison_words(text);
    // The audio can start on the last words of the text before it.
    const size_t repeated = steno::repeated_start(steno::comparison_words(joined(recovered)), previous);
    recovered.erase(
        recovered.begin(),
        recovered.begin() + static_cast<std::ptrdiff_t>(repeated == 0 ? 0 : tokens_before_word(recovered, repeated))
    );
    const std::vector<std::string> words = steno::comparison_words(joined(recovered));
    const steno::Opening opening = steno::locate_opening(words, original);
    if (opening.found
        ? steno::skips_opening(words, original, previous)
        : steno::comes_before(words, original, confirmation)) {
        recovered.resize(tokens_before_word(recovered, opening.heard_at));
        const std::vector<std::string> added = steno::comparison_words(joined(recovered));
        if (steno::is_repetition_loop(steno::longest_repetition(added))
            || steno::copied_fraction(added, previous) >= steno::kMinimumCopiedFraction
            || steno::copied_fraction(added, following) >= steno::kMinimumCopiedFraction
            || steno::copied_fraction(added, original) >= steno::kMinimumCopiedFraction
            || !supported(joined(recovered))) {
            return false;
        }
        std::vector<TokenView> kept = tokens;
        drop_special_tokens(context, kept);
        recovered.insert(
            recovered.end(),
            kept.begin() + static_cast<std::ptrdiff_t>(tokens_before_word(kept, opening.window_at)),
            kept.end()
        );
    } else if (opening.found || !steno::opening_restored(original, words, previous, following)
        || !supported(joined(recovered))) {
        return false;
    }
    text = joined(recovered);
    tokens = std::move(recovered);
    return true;
}

// Decode again, from the same audio and with no text in front of it, every
// window that skipped its opening. The new text is used only when it has the
// opening and nothing the window held is lost. A window that skipped
// far ahead can hold the next window's words, so the last window goes first and
// each one is judged against the finished text of the window after it. Every
// other window keeps its place and its text.
//
// Returns false only when the request was cancelled.
bool recover_skipped_openings(
    whisper_context * context,
    const whisper_full_params & decoded_parameters,
    const std::vector<float> & samples,
    std::atomic<bool> * abort_requested,
    std::vector<SegmentView> & segments
) {
    whisper_full_params parameters = decoded_parameters;
    parameters.no_context = true;
    parameters.initial_prompt = nullptr;
    // Never the text of one window in front of the next, either.
    parameters.n_max_text_ctx = 0;
    std::unique_ptr<whisper_state, decltype(&whisper_free_state)> state(nullptr, &whisper_free_state);
    for (size_t index = segments.size(); index-- > 0;) {
        SegmentView & window = segments[index];
        if (window.skipped_opening.empty()) {
            continue;
        }
        const size_t start = static_cast<size_t>(window.window_start) * kSamplesPerCentisecond;
        const size_t end = std::min(samples.size(), static_cast<size_t>(window.window_end) * kSamplesPerCentisecond);
        if (start >= end) {
            continue;
        }
        if (state == nullptr) {
            state.reset(whisper_init_state(context));
            if (state == nullptr) {
                return true;
            }
        }
        const std::vector<std::string> previous =
            steno::comparison_words(index > 0 ? segments[index - 1].text : std::string());
        const std::vector<std::string> following =
            steno::comparison_words(index + 1 < segments.size() ? segments[index + 1].text : std::string());
        // A decode without timestamps can stop early, so the second try has
        // them. That one can stop early too, so the last goes in short pieces.
        enum class Try { Plain, Timed, Pieces };
        std::vector<std::string> last_words;
        for (const Try way : {Try::Plain, Try::Timed, Try::Pieces}) {
            parameters.no_timestamps = way != Try::Timed;
            std::string text;
            std::vector<TokenView> tokens;
            for (const auto & piece : steno::recovery_pieces(
                     samples.data() + start,
                     end - start,
                     way == Try::Pieces ? kRecoveryPieceSamples : end - start,
                     kRecoveryEnergyFrameSamples,
                     kRecoveryMinimumTailSamples)) {
                if (abort_requested != nullptr && abort_requested->load(std::memory_order_relaxed)) {
                    return false;
                }
                if (!decode_span(
                        context, state.get(), parameters, samples,
                        start + piece.first, start + piece.second, text, tokens)) {
                    return abort_requested == nullptr
                        || !abort_requested->load(std::memory_order_relaxed);
                }
            }
            // The decode can end on a later stretch, so encode the window again.
            const auto supported = [&](const std::string & added) {
                return whisper_pcm_to_mel_with_state(
                           context, state.get(), samples.data() + start, static_cast<int>(end - start),
                           parameters.n_threads) == 0
                    && whisper_encode_with_state(context, state.get(), 0, parameters.n_threads) == 0
                    && may_add(context, state.get(), parameters, abort_requested, added);
            };
            if (restore_opening(
                    context, window.text, window.tokens, std::move(tokens), previous, following, last_words,
                    supported)) {
                break;
            }
            last_words = steno::comparison_words(text);
            if (way == Try::Plain && steno::is_false_alarm(
                    window.skipped_opening, steno::comparison_words(window.text), last_words)) {
                break;
            }
        }
    }
    return true;
}

// The decoder can end a window's text early and call the rest of the window
// finished, which mostly happens at the end of a recording. Decode what it left
// by itself and add the words, unless a window beside it already holds them.
//
// Returns false only when the request was cancelled.
bool recover_unwritten_audio(
    whisper_context * context,
    const whisper_full_params & decoded_parameters,
    const std::vector<float> & samples,
    std::atomic<bool> * abort_requested,
    std::vector<SegmentView> & segments
) {
    whisper_full_params parameters = decoded_parameters;
    parameters.no_context = true;
    parameters.no_timestamps = true;
    parameters.initial_prompt = nullptr;
    std::unique_ptr<whisper_state, decltype(&whisper_free_state)> state(nullptr, &whisper_free_state);
    for (size_t index = 0; index < segments.size(); ++index) {
        SegmentView & window = segments[index];
        const bool last = index + 1 == segments.size();
        const int64_t limit = last ? window_limit_for(samples.size()) : segments[index + 1].window_start;
        if (window.window_start < 0 || limit - window.processed_end < kMaximumUnwrittenAudio
            || limit - window.processed_end > kWindowCentiseconds) {
            continue;
        }
        if (abort_requested != nullptr && abort_requested->load(std::memory_order_relaxed)) {
            return false;
        }
        if (state == nullptr) {
            state.reset(whisper_init_state(context));
            if (state == nullptr) {
                return true;
            }
        }
        std::string text;
        std::vector<TokenView> tokens;
        if (!decode_span(
                context, state.get(), parameters, samples,
                static_cast<size_t>(window.processed_end) * kSamplesPerCentisecond,
                std::min(samples.size(), static_cast<size_t>(limit) * kSamplesPerCentisecond),
                text, tokens)) {
            return abort_requested == nullptr || !abort_requested->load(std::memory_order_relaxed);
        }
        const std::vector<std::string> words = steno::comparison_words(text);
        if (words.size() < steno::kMinimumSkippedWords
            || steno::runs_words_together(text) || steno::runs_words_together(window.text)
            || steno::already_written(words, steno::comparison_words(window.text))
            || (!last && steno::copied_fraction(words, steno::comparison_words(segments[index + 1].text))
                >= steno::kMinimumCopiedFraction)
            || !may_add(context, state.get(), parameters, abort_requested, text)) {
            continue;
        }
        window.text += text;
        std::move(tokens.begin(), tokens.end(), std::back_inserter(window.tokens));
        window.processed_end = limit;
    }
    return true;
}

// Decode again every window that lost the speech it holds (see
// steno_window_recovery.h), and keep the recovered text where it is clearly
// better. A recovered window is decoded in short pieces with a fresh state,
// so it is not conditioned on the defective text or on the request prompt.
// Each piece is conditioned on the text just before it instead, but only on
// text that passed these checks, which keeps the sentence case and
// punctuation of the surrounding windows. Only windows that produced a
// segment are examined, so a window the decoder judged to hold no speech
// stays empty.
//
// Returns false only when the request was cancelled. A recovery decode that
// fails otherwise leaves the remaining windows as they were decoded.
bool recover_defective_windows(
    whisper_context * context,
    const whisper_full_params & decoded_parameters,
    const std::vector<float> & samples,
    std::atomic<bool> * abort_requested,
    std::vector<SegmentView> & segments
) {
    std::vector<std::vector<std::string>> decoded_words(segments.size());
    for (size_t index = 0; index < segments.size(); ++index) {
        decoded_words[index] = steno::comparison_words(segments[index].text);
    }

    whisper_full_params parameters = decoded_parameters;
    parameters.no_context = true;
    // Each piece is shorter than a window.
    parameters.no_timestamps = true;
    std::unique_ptr<whisper_state, decltype(&whisper_free_state)> state(nullptr, &whisper_free_state);
    std::string context_text;
    int64_t context_end = -1;
    const std::vector<std::string> no_words;
    bool emptied = false;
    for (size_t index = 0; index < segments.size(); ++index) {
        const int64_t seek = segments[index].window_start;
        const int64_t window_end = segments[index].window_end;
        if (seek < 0) {
            continue;
        }
        const std::vector<std::string> * previous = &no_words;
        for (size_t candidate = 0; candidate < index; ++candidate) {
            if (segments[candidate].window_end == seek) {
                previous = &decoded_words[candidate];
            }
        }
        const size_t start = static_cast<size_t>(seek) * kSamplesPerCentisecond;
        const size_t end = std::min(
            samples.size(),
            static_cast<size_t>(window_end) * kSamplesPerCentisecond
        );
        if (start >= end) {
            continue;
        }
        const double seconds = static_cast<double>(end - start) / WHISPER_SAMPLE_RATE;
        const steno::WindowDefect defect =
            steno::classify_window(decoded_words[index], *previous, seconds);
        if (defect == steno::WindowDefect::None) {
            context_text = segments[index].text;
            context_end = window_end;
            continue;
        }
        if (abort_requested != nullptr && abort_requested->load(std::memory_order_relaxed)) {
            return false;
        }
        if (state == nullptr) {
            state.reset(whisper_init_state(context));
            if (state == nullptr) {
                return true;
            }
        }

        SegmentView recovered;
        recovered.processed_start = segments[index].processed_start;
        recovered.processed_end = segments[index].processed_end;
        recovered.window_start = seek;
        recovered.window_end = window_end;
        // Everything the pieces wrote, with the text the audio doesn't support.
        std::string written;
        std::string preceding = context_end == seek ? context_text : std::string();
        const std::vector<std::string> prompt_words = steno::comparison_words(recovery_context(preceding));
        for (const auto & piece : steno::recovery_pieces(
                 samples.data() + start,
                 end - start,
                 kRecoveryPieceSamples,
                 kRecoveryEnergyFrameSamples,
                 kRecoveryMinimumTailSamples)) {
            const std::string prompt = recovery_context(preceding);
            parameters.initial_prompt = prompt.empty() ? nullptr : prompt.c_str();
            std::string piece_text;
            std::vector<TokenView> piece_tokens;
            if (!decode_span(
                    context, state.get(), parameters, samples, start + piece.first, start + piece.second,
                    piece_text, piece_tokens)) {
                return abort_requested == nullptr
                    || !abort_requested->load(std::memory_order_relaxed);
            }
            // The text in front of a piece can make the decoder skip its
            // opening too.
            const std::vector<std::string> piece_words = steno::comparison_words(piece_text);
            const std::vector<std::string> preceding_words = steno::comparison_words(preceding);
            std::vector<std::string> heard;
            if (!prompt.empty() && needs_timestamps(samples.size())
                && window_skips_opening(context, state.get(), parameters, piece_words, preceding_words, heard)) {
                std::string text;
                std::vector<TokenView> tokens;
                parameters.initial_prompt = nullptr;
                if (!decode_span(
                        context, state.get(), parameters, samples, start + piece.first, start + piece.second,
                        text, tokens)) {
                    return abort_requested == nullptr
                        || !abort_requested->load(std::memory_order_relaxed);
                }
                const double piece_seconds = static_cast<double>(piece.second - piece.first) / WHISPER_SAMPLE_RATE;
                if (steno::recovery_replaces(
                        steno::classify_window(piece_words, preceding_words, piece_seconds),
                        piece_words, steno::comparison_words(text), preceding_words, no_words)) {
                    piece_text = std::move(text);
                    piece_tokens = std::move(tokens);
                } else {
                    restore_opening(
                        context, piece_text, piece_tokens, std::move(tokens), preceding_words, no_words, no_words,
                        [&](const std::string & added) { return may_add(context, state.get(), parameters, abort_requested, added); });
                }
            }
            written += piece_text;
            // A long recording has room for long pauses, and the decoder
            // invents text for them. Short dictations keep today's text.
            steno::SupportScores scores;
            if (needs_timestamps(samples.size()) && !piece_text.empty()
                && score_against_silence(context, state.get(), parameters, abort_requested, piece_text, scores)
                && !steno::other_words_supported(scores)) {
                piece_text.clear();
                piece_tokens.clear();
            }
            recovered.text += piece_text;
            std::move(piece_tokens.begin(), piece_tokens.end(), std::back_inserter(recovered.tokens));
            if (!piece_text.empty()) {
                preceding = piece_text;
            }
        }
        const auto replaces = [&](const std::string & text) {
            return steno::recovery_replaces(
                defect, decoded_words[index], steno::comparison_words(text), *previous, prompt_words);
        };
        // Leaving out unsupported text must not keep a loop that the whole
        // retry would have replaced.
        if (replaces(recovered.text)
            || (defect == steno::WindowDefect::RepetitionLoop && replaces(written))) {
            segments[index] = std::move(recovered);
            if (segments[index].text.empty()) {
                emptied = true;
                continue;
            }
            context_text = segments[index].text;
            context_end = window_end;
        }
    }
    // A window without speech has no segment.
    if (emptied) {
        segments.erase(
            std::remove_if(
                segments.begin(), segments.end(), [](const SegmentView & segment) { return segment.text.empty(); }),
            segments.end());
    }
    return true;
}

bool transcribe(
    whisper_context * context,
    whisper_vad_context *& vad_context,
    std::string & loaded_vad_model_path,
    const RequestConfiguration & request,
    std::string & output_json,
    std::atomic<bool> * abort_requested = nullptr,
    const std::vector<uint8_t> * pcm_snapshot = nullptr,
    ErrorCategory * failure_category = nullptr
) {
    if (failure_category != nullptr) {
        *failure_category = ErrorCategory::Inference;
    }
    if (request.language != "auto" && whisper_lang_id(request.language.c_str()) == -1) {
        return false;
    }

    std::vector<float> samples;
    if (pcm_snapshot != nullptr) {
        if ((pcm_snapshot->size() % 2) != 0) {
            return false;
        }
        samples.resize(pcm_snapshot->size() / 2);
        for (size_t index = 0; index < samples.size(); ++index) {
            samples[index] = static_cast<float>(static_cast<int16_t>(
                read_le_u16(pcm_snapshot->data() + index * 2)
            )) / 32768.0f;
        }
    } else if (!read_pcm_wave(request.audio_path, samples)) {
        return false;
    }

    whisper_full_params parameters = whisper_full_default_params(WHISPER_SAMPLING_GREEDY);
    parameters.strategy = request.beam_size > 1 ? WHISPER_SAMPLING_BEAM_SEARCH : WHISPER_SAMPLING_GREEDY;
    parameters.n_threads = request.threads;
    parameters.no_context = true;
    // decode_windows turns timestamps on for a recording longer than one window.
    parameters.no_timestamps = true;
    parameters.token_timestamps = true;
    parameters.print_realtime = false;
    parameters.print_progress = false;
    parameters.print_timestamps = false;
    parameters.print_special = false;
    const char * language = whisper_is_multilingual(context) ? request.language.c_str() : "en";
    parameters.language = language;
    parameters.initial_prompt = request.prompt.c_str();
    parameters.suppress_regex = request.suppress_regex.empty() ? nullptr : request.suppress_regex.c_str();
    parameters.suppress_nst = request.suppress_non_speech_tokens;
    parameters.greedy.best_of = request.best_of;
    parameters.beam_search.beam_size = request.beam_size;
    parameters.temperature = 0.0f;
    parameters.temperature_inc = 0.2f;
    parameters.entropy_thold = 2.4f;
    parameters.logprob_thold = -1.0f;
    parameters.no_speech_thold = 0.6f;
    parameters.vad = false;
    parameters.vad_model_path = nullptr;
    parameters.vad_params.threshold = 0.5f;
    parameters.vad_params.min_speech_duration_ms = 250;
    parameters.vad_params.min_silence_duration_ms = 100;
    parameters.vad_params.max_speech_duration_s = FLT_MAX;
    parameters.vad_params.speech_pad_ms = 30;
    parameters.vad_params.samples_overlap = 0.1f;
    if (abort_requested != nullptr) {
        parameters.abort_callback = [](void * user_data) {
            return static_cast<std::atomic<bool> *>(user_data)->load(std::memory_order_relaxed);
        };
        parameters.abort_callback_user_data = abort_requested;
    }

    PreparedAudio prepared;
    if (!request.vad_model_path.empty()) {
        if (failure_category != nullptr) {
            *failure_category = ErrorCategory::VADIntegrity;
        }
        if (vad_context == nullptr || loaded_vad_model_path != request.vad_model_path) {
            if (vad_context != nullptr) {
                whisper_vad_free(vad_context);
                vad_context = nullptr;
            }
            const whisper_vad_context_params vad_context_parameters = bounded_vad_context_parameters();
            vad_context = whisper_vad_init_from_file_with_params(
                request.vad_model_path.c_str(),
                vad_context_parameters
            );
            if (vad_context == nullptr) {
                loaded_vad_model_path.clear();
                return false;
            }
            loaded_vad_model_path = request.vad_model_path;
        }
        if (!prepare_vad_audio(vad_context, parameters.vad_params, samples, prepared)) {
            whisper_vad_free(vad_context);
            vad_context = nullptr;
            loaded_vad_model_path.clear();
            return false;
        }
    } else {
        prepared.samples = std::move(samples);
    }
    if (failure_category != nullptr) {
        *failure_category = ErrorCategory::Inference;
    }

    std::unique_ptr<whisper_state, decltype(&whisper_free_state)> state(
        whisper_init_state(context),
        &whisper_free_state
    );
    if (state == nullptr) {
        return false;
    }
    std::vector<SegmentView> segments;
    if (prepared.speech_detected
        && !decode_windows(
            context,
            state.get(),
            parameters,
            prepared.samples.data(),
            prepared.samples.size(),
            segments
        )) {
        return false;
    }
    // Recovered windows still pass through prompt verification below.
    if (!recover_defective_windows(context, parameters, prepared.samples, abort_requested, segments)
        || !recover_skipped_openings(context, parameters, prepared.samples, abort_requested, segments)
        || (needs_timestamps(prepared.samples.size())
            && !recover_unwritten_audio(context, parameters, prepared.samples, abort_requested, segments))) {
        return false;
    }
    VerificationReport verification;
    const bool verified = verify_prompted_segments(
        context,
        state.get(),
        parameters,
        request,
        prepared.samples,
        false,
        abort_requested,
        segments,
        verification
    );
    output_json = transcript_json(
        segments,
        prepared.time_mapping,
        verified && verification.triggered ? &verification : nullptr
    );
    return output_json.size() <= kMaximumPayloadBytes;
}

bool transcribe_preview(
    whisper_context * context,
    const RequestConfiguration & request,
    const std::vector<int16_t> & pcm,
    std::atomic<bool> & abort_requested,
    std::string & text
) {
    if (request.language != "auto" && whisper_lang_id(request.language.c_str()) == -1) {
        return false;
    }
    std::vector<float> samples(pcm.size());
    for (size_t index = 0; index < pcm.size(); ++index) {
        samples[index] = static_cast<float>(pcm[index]) / 32768.0f;
    }

    whisper_full_params parameters = whisper_full_default_params(WHISPER_SAMPLING_GREEDY);
    parameters.strategy = request.beam_size > 1 ? WHISPER_SAMPLING_BEAM_SEARCH : WHISPER_SAMPLING_GREEDY;
    parameters.n_threads = request.threads;
    parameters.no_context = true;
    parameters.no_timestamps = true;
    parameters.token_timestamps = false;
    parameters.single_segment = false;
    parameters.print_realtime = false;
    parameters.print_progress = false;
    parameters.print_timestamps = false;
    parameters.print_special = false;
    parameters.language = whisper_is_multilingual(context) ? request.language.c_str() : "en";
    parameters.initial_prompt = request.prompt.c_str();
    parameters.suppress_regex = request.suppress_regex.empty() ? nullptr : request.suppress_regex.c_str();
    parameters.suppress_nst = request.suppress_non_speech_tokens;
    parameters.greedy.best_of = request.best_of;
    parameters.beam_search.beam_size = request.beam_size;
    parameters.temperature = 0.0f;
    parameters.temperature_inc = 0.2f;
    parameters.entropy_thold = 2.4f;
    parameters.logprob_thold = -1.0f;
    parameters.no_speech_thold = 0.6f;
    parameters.vad = false;
    parameters.vad_model_path = nullptr;
    parameters.abort_callback = [](void * user_data) {
        return static_cast<std::atomic<bool> *>(user_data)->load(std::memory_order_relaxed);
    };
    parameters.abort_callback_user_data = &abort_requested;

    std::unique_ptr<whisper_state, decltype(&whisper_free_state)> state(
        whisper_init_state(context),
        &whisper_free_state
    );
    if (state == nullptr) {
        return false;
    }
    if (!samples.empty()
        && whisper_full_with_state(
            context,
            state.get(),
            parameters,
            samples.data(),
            static_cast<int>(samples.size())
        ) != 0) {
        return false;
    }
    std::vector<SegmentView> segments = collect_segments(context, state.get());
    locate_fixed_windows(segments, window_limit_for(samples.size()));
    VerificationReport verification;
    // Provisional text is display-only, so a rejected preview window carries
    // the prompt-free hypothesis without a vocabulary retry.
    (void) verify_prompted_segments(
        context,
        state.get(),
        parameters,
        request,
        samples,
        true,
        &abort_requested,
        segments,
        verification
    );
    std::ostringstream output;
    for (const SegmentView & segment : segments) {
        output << segment.text;
        if (output.tellp() > static_cast<std::streampos>(kMaximumHypothesisBytes)) {
            return false;
        }
    }
    text = output.str();
    return text.size() <= kMaximumHypothesisBytes;
}

bool detect_preview_speech(
    whisper_vad_context *& vad_context,
    std::string & loaded_vad_model_path,
    const RequestConfiguration & request,
    const std::vector<int16_t> & pcm,
    std::atomic<bool> & abort_requested,
    PreviewSpeechEvidence & evidence
) {
    evidence = PreviewSpeechEvidence::Unknown;
    if (request.vad_model_path.empty()) {
        return true;
    }
    if (abort_requested.load(std::memory_order_relaxed)) {
        return false;
    }
    try {
        if (vad_context == nullptr || loaded_vad_model_path != request.vad_model_path) {
            if (vad_context != nullptr) {
                whisper_vad_free(vad_context);
                vad_context = nullptr;
            }
            const whisper_vad_context_params context_parameters = bounded_vad_context_parameters();
            vad_context = whisper_vad_init_from_file_with_params(
                request.vad_model_path.c_str(),
                context_parameters
            );
            if (vad_context == nullptr) {
                loaded_vad_model_path.clear();
                return true;
            }
            loaded_vad_model_path = request.vad_model_path;
        }
        if (pcm.empty()) {
            evidence = PreviewSpeechEvidence::NoSpeech;
            return !abort_requested.load(std::memory_order_relaxed);
        }

        std::vector<float> samples(pcm.size());
        for (size_t index = 0; index < pcm.size(); ++index) {
            samples[index] = static_cast<float>(pcm[index]) / 32768.0f;
        }
        whisper_vad_params parameters = whisper_vad_default_params();
        parameters.threshold = 0.12f;
        // Preview evidence is decode-scoped and must qualify before the canonical
        // final-transcription VAD gate runs. A 50 ms minimum admits sustained
        // early speech split across a 200 ms scheduling boundary while still rejecting
        // shorter transients. The lower preview-only threshold admits the public
        // JFK onset, whose short-window probability remains below the canonical
        // 0.5 threshold; final transcription retains its 0.5/250 ms gate.
        parameters.min_speech_duration_ms = 50;
        parameters.min_silence_duration_ms = 100;
        parameters.max_speech_duration_s = FLT_MAX;
        parameters.speech_pad_ms = 30;
        parameters.samples_overlap = 0.1f;
        PreparedAudio prepared;
        if (!prepare_vad_audio(vad_context, parameters, samples, prepared)) {
            // Failed evidence is Unknown, never confirmed silence. Discard the
            // contaminated VAD state and let finalization evaluate the full capture
            // afresh without forcing the live session onto an unguarded fallback.
            whisper_vad_free(vad_context);
            vad_context = nullptr;
            loaded_vad_model_path.clear();
            return !abort_requested.load(std::memory_order_relaxed);
        }
        if (abort_requested.load(std::memory_order_relaxed)) {
            return false;
        }
        evidence = prepared.speech_detected
            ? PreviewSpeechEvidence::Speech
            : PreviewSpeechEvidence::NoSpeech;
        return true;
    } catch (...) {
        if (vad_context != nullptr) {
            whisper_vad_free(vad_context);
            vad_context = nullptr;
        }
        loaded_vad_model_path.clear();
        return !abort_requested.load(std::memory_order_relaxed);
    }
}

int run_version_1(whisper_context * context) {
    whisper_vad_context * vad_context = nullptr;
    std::string loaded_vad_model_path;
    int exit_code = 0;
    for (;;) {
        Frame request;
        if (!read_frame(request, kVersion1)) {
            break;
        }
        if (request.operation == Operation::Shutdown) {
            if (vad_context != nullptr) {
                whisper_vad_free(vad_context);
            }
            free_asr_context(context);
            return write_frame(response_frame(request, Operation::Stopped)) ? 0 : 67;
        }
        if (request.operation != Operation::Transcribe) {
            write_error(request, ErrorCategory::Protocol);
            exit_code = 65;
            break;
        }

        RequestConfiguration configuration;
        if (!parse_request(request, configuration)) {
            write_error(request, ErrorCategory::Protocol);
            continue;
        }
        std::string json;
        bool succeeded = false;
        ErrorCategory failure_category = ErrorCategory::Inference;
        try {
            succeeded = transcribe(
                context,
                vad_context,
                loaded_vad_model_path,
                configuration,
                json,
                nullptr,
                nullptr,
                &failure_category
            );
        } catch (...) {
            succeeded = false;
        }
        if (!succeeded) {
            write_error(request, failure_category);
            continue;
        }
        Frame response = response_frame(request, Operation::Result);
        response.payload.assign(json.begin(), json.end());
        if (!write_frame(response)) {
            exit_code = 67;
            break;
        }
    }
    if (vad_context != nullptr) {
        whisper_vad_free(vad_context);
    }
    free_asr_context(context);
    return exit_code;
}

struct PreviewRequest {
    Frame frame;
    uint64_t revision = 0;
    uint64_t watermark = 0;
    RequestConfiguration configuration;
    std::vector<int16_t> samples;
    std::vector<int16_t> evidence_samples;
};

struct FinalRequest {
    Frame frame;
    uint64_t expected_samples = 0;
    uint64_t expected_hash = kFNV1aOffsetBasis;
    uint64_t streamed_samples = 0;
    uint64_t streamed_hash = kFNV1aOffsetBasis;
    bool streamed_accounting_valid = true;
    RequestConfiguration configuration;
};

struct OneShotRequest {
    Frame frame;
    RequestConfiguration configuration;
};

struct StreamRuntime {
    std::mutex mutex;
    std::condition_variable condition;
    std::mutex writer_mutex;
    Frame session;
    RequestConfiguration preview_configuration;
    std::vector<int16_t> rolling_samples;
    uint64_t next_sequence = 0;
    uint64_t total_samples = 0;
    uint64_t last_revision = 0;
    uint64_t last_decode_watermark = 0;
    uint64_t audio_hash = kFNV1aOffsetBasis;
    bool active = false;
    bool finishing = false;
    bool preview_enabled = true;
    bool streamed_accounting_valid = true;
    bool one_shot_active = false;
    bool shutdown = false;
    std::optional<PreviewRequest> pending_preview;
    std::optional<FinalRequest> pending_final;
    std::optional<OneShotRequest> pending_one_shot;
    std::atomic<bool> abort_requested{false};
};

bool write_stream_frame(StreamRuntime & runtime, const Frame & frame) {
    std::lock_guard<std::mutex> lock(runtime.writer_mutex);
    return write_frame(frame);
}

bool write_stream_error(StreamRuntime & runtime, const Frame & frame, ErrorCategory category) {
    Frame response = response_frame(frame, Operation::Error);
    append_u32(response.payload, static_cast<uint32_t>(category));
    append_u16(response.payload, static_cast<uint16_t>(frame.operation));
    append_u16(response.payload, 0);
    uint64_t discriminator = std::numeric_limits<uint64_t>::max();
    if ((frame.operation == Operation::AudioAppend
            || frame.operation == Operation::StreamDecode)
        && frame.payload.size() >= sizeof(uint64_t)) {
        discriminator = read_u64(frame.payload.data());
    }
    append_u64(response.payload, discriminator);
    return write_stream_frame(runtime, response);
}

bool valid_stream_identity(const StreamRuntime & runtime, const Frame & frame) {
    return runtime.active
        && same_request_identity(runtime.session, frame);
}

void streaming_worker(whisper_context * context, StreamRuntime & runtime) {
    whisper_vad_context * vad_context = nullptr;
    std::string loaded_vad_model_path;
    for (;;) {
        std::optional<PreviewRequest> preview;
        std::optional<FinalRequest> final_request;
        std::optional<OneShotRequest> one_shot;
        {
            std::unique_lock<std::mutex> lock(runtime.mutex);
            runtime.condition.wait(lock, [&] {
                return runtime.shutdown || runtime.pending_final.has_value()
                    || runtime.pending_one_shot.has_value()
                    || runtime.pending_preview.has_value();
            });
            if (runtime.shutdown) {
                break;
            }
            if (runtime.pending_final.has_value()) {
                final_request = std::move(runtime.pending_final);
                runtime.pending_final.reset();
                runtime.pending_preview.reset();
            } else if (runtime.pending_one_shot.has_value()) {
                one_shot = std::move(runtime.pending_one_shot);
                runtime.pending_one_shot.reset();
            } else {
                preview = std::move(runtime.pending_preview);
                runtime.pending_preview.reset();
            }
            runtime.abort_requested.store(false, std::memory_order_relaxed);
        }

        if (one_shot.has_value()) {
            std::string json;
            bool succeeded = false;
            ErrorCategory failure_category = ErrorCategory::Inference;
            try {
                succeeded = transcribe(
                    context,
                    vad_context,
                    loaded_vad_model_path,
                    one_shot->configuration,
                    json,
                    &runtime.abort_requested,
                    nullptr,
                    &failure_category
                );
            } catch (...) {
                succeeded = false;
            }
            bool should_respond = false;
            {
                std::lock_guard<std::mutex> lock(runtime.mutex);
                should_respond = !runtime.shutdown;
                runtime.one_shot_active = false;
            }
            if (should_respond) {
                if (!succeeded) {
                    write_stream_error(runtime, one_shot->frame, failure_category);
                } else {
                    Frame response = response_frame(one_shot->frame, Operation::Result);
                    response.payload.assign(json.begin(), json.end());
                    write_stream_frame(runtime, response);
                }
            }
            continue;
        }

        if (final_request.has_value()) {
            std::vector<uint8_t> canonical_pcm;
            bool canonical_matches = read_pcm_wave_bytes(
                final_request->configuration.audio_path,
                canonical_pcm
            );
            const uint64_t canonical_samples = canonical_pcm.size() / 2;
            const uint64_t canonical_hash = fnv1a_update(
                kFNV1aOffsetBasis,
                canonical_pcm.data(),
                canonical_pcm.size()
            );
            canonical_matches = canonical_matches
                && canonical_samples == final_request->expected_samples
                && canonical_hash == final_request->expected_hash
                && final_request->streamed_accounting_valid
                && final_request->streamed_samples == final_request->expected_samples
                && final_request->streamed_hash == final_request->expected_hash;
            std::string json;
            bool succeeded = false;
            ErrorCategory failure_category = ErrorCategory::Inference;
            if (canonical_matches) {
                try {
                    succeeded = transcribe(
                        context,
                        vad_context,
                        loaded_vad_model_path,
                        final_request->configuration,
                        json,
                        &runtime.abort_requested,
                        &canonical_pcm,
                        &failure_category
                    );
                } catch (...) {
                    succeeded = false;
                }
            }

            bool should_respond = false;
            {
                std::lock_guard<std::mutex> lock(runtime.mutex);
                should_respond = !runtime.shutdown
                    && runtime.active
                    && same_request_identity(runtime.session, final_request->frame);
                if (should_respond) {
                    runtime.active = false;
                    runtime.finishing = false;
                    runtime.rolling_samples.clear();
                }
            }
            if (should_respond) {
                if (!canonical_matches) {
                    write_stream_error(runtime, final_request->frame, ErrorCategory::Audio);
                } else if (!succeeded) {
                    write_stream_error(runtime, final_request->frame, failure_category);
                } else {
                    Frame response = response_frame(final_request->frame, Operation::FinalResult);
                    response.payload.assign(json.begin(), json.end());
                    write_stream_frame(runtime, response);
                }
            }
            continue;
        }

        std::string text;
        PreviewSpeechEvidence speech_evidence = PreviewSpeechEvidence::Unknown;
        bool succeeded = false;
        try {
            succeeded = detect_preview_speech(
                vad_context,
                loaded_vad_model_path,
                preview->configuration,
                preview->evidence_samples,
                runtime.abort_requested,
                speech_evidence
            );
            // Silence evidence covers only audio appended since the previous
            // preview. Its text is suppressed by the provisional reducer, so
            // decoding the older rolling window cannot improve this response.
            // Unknown evidence keeps the existing decoding path; only confirmed
            // silence avoids allocating a decoder state and running ASR.
            if (succeeded
                && speech_evidence != PreviewSpeechEvidence::NoSpeech
                && !runtime.abort_requested.load(std::memory_order_relaxed)) {
                succeeded = transcribe_preview(
                    context,
                    preview->configuration,
                    preview->samples,
                    runtime.abort_requested,
                    text
                );
            }
        } catch (...) {
            succeeded = false;
        }
        bool response_allowed = false;
        {
            std::lock_guard<std::mutex> lock(runtime.mutex);
            response_allowed = preview.has_value()
                && !runtime.shutdown
                && runtime.active
                && !runtime.finishing
                && runtime.preview_enabled
                && same_request_identity(runtime.session, preview->frame);
        }
        if (response_allowed) {
            if (!succeeded) {
                write_stream_error(runtime, preview->frame, ErrorCategory::Inference);
            } else {
                Frame response = response_frame(preview->frame, Operation::Hypothesis);
                append_u64(response.payload, preview->revision);
                append_u64(response.payload, preview->watermark);
                append_u64(response.payload, monotonic_nanoseconds());
                append_u32(response.payload, static_cast<uint32_t>(speech_evidence));
                append_string(response.payload, text);
                write_stream_frame(runtime, response);
            }
        }
    }
    if (vad_context != nullptr) {
        whisper_vad_free(vad_context);
    }
}

int run_version_2(
    whisper_context * context,
    const Frame & load_request,
    const RuntimeIdentity & identity
) {
    StreamRuntime runtime;
    runtime.session.version = kVersion2;
    runtime.rolling_samples.reserve(kPreviewWindowSamples);
    (void) load_request;
    std::thread worker(streaming_worker, context, std::ref(runtime));
    int exit_code = 0;
    std::optional<Frame> shutdown_request;

    for (;;) {
        Frame request;
        if (!read_frame(request, kVersion2)) {
            exit_code = 65;
            break;
        }
        if (request.operation == Operation::Shutdown) {
            if (!request.payload.empty() || request.generation != 0) {
                write_stream_error(runtime, request, ErrorCategory::Protocol);
                continue;
            }
            shutdown_request = request;
            break;
        }

        if (request.operation == Operation::StreamStart) {
            PayloadReader reader(request.payload);
            RequestConfiguration configuration;
            if (!parse_stream_configuration(reader, configuration)
                || !reader.exhausted()
                || configuration.vad_identity != identity.vad) {
                write_stream_error(runtime, request, ErrorCategory::Protocol);
                continue;
            }
            bool accepted = false;
            {
                std::lock_guard<std::mutex> lock(runtime.mutex);
                if (!runtime.active && !runtime.one_shot_active) {
                    runtime.session = request;
                    runtime.preview_configuration = std::move(configuration);
                    runtime.rolling_samples.clear();
                    runtime.next_sequence = 0;
                    runtime.total_samples = 0;
                    runtime.last_revision = 0;
                    runtime.last_decode_watermark = 0;
                    runtime.audio_hash = kFNV1aOffsetBasis;
                    runtime.active = true;
                    runtime.finishing = false;
                    runtime.preview_enabled = true;
                    runtime.streamed_accounting_valid = true;
                    runtime.pending_preview.reset();
                    runtime.pending_final.reset();
                    accepted = true;
                }
            }
            if (accepted) {
                Frame response = response_frame(request, Operation::StreamStarted);
                append_identity_payload(response.payload, identity);
                write_stream_frame(runtime, response);
            } else {
                write_stream_error(runtime, request, ErrorCategory::Protocol);
            }
            continue;
        }

        if (request.operation == Operation::Transcribe) {
            RequestConfiguration configuration;
            const bool parsed = parse_request(request, configuration);
            bool accepted = false;
            {
                std::lock_guard<std::mutex> lock(runtime.mutex);
                if (parsed && !runtime.active && !runtime.one_shot_active) {
                    runtime.one_shot_active = true;
                    runtime.pending_one_shot = OneShotRequest{request, std::move(configuration)};
                    runtime.condition.notify_one();
                    accepted = true;
                }
            }
            if (!accepted) {
                write_stream_error(runtime, request, ErrorCategory::Protocol);
            }
            continue;
        }

        if (request.operation == Operation::AudioAppend) {
            PayloadReader reader(request.payload);
            uint64_t sequence = 0;
            uint64_t sample_offset = 0;
            uint32_t sample_count = 0;
            const uint8_t * pcm_bytes = nullptr;
            const bool parsed = reader.read_u64(sequence)
                && reader.read_u64(sample_offset)
                && reader.read_u32(sample_count)
                && sample_count > 0
                && sample_count <= kMaximumAudioAppendBytes / 2
                && reader.read_bytes(static_cast<size_t>(sample_count) * 2, pcm_bytes)
                && reader.exhausted();
            bool accepted = false;
            uint64_t watermark = 0;
            {
                std::lock_guard<std::mutex> lock(runtime.mutex);
                if (parsed && valid_stream_identity(runtime, request)
                    && !runtime.finishing
                    && sequence == runtime.next_sequence
                    && sample_offset == runtime.total_samples
                    && runtime.total_samples <= kMaximumStreamSamples - sample_count) {
                    runtime.audio_hash = fnv1a_update(
                        runtime.audio_hash,
                        pcm_bytes,
                        static_cast<size_t>(sample_count) * 2
                    );
                    runtime.total_samples += sample_count;
                    runtime.next_sequence += 1;
                    watermark = runtime.total_samples;
                    const size_t old_size = runtime.rolling_samples.size();
                    runtime.rolling_samples.resize(old_size + sample_count);
                    for (uint32_t index = 0; index < sample_count; ++index) {
                        runtime.rolling_samples[old_size + index] = static_cast<int16_t>(
                            read_le_u16(pcm_bytes + static_cast<size_t>(index) * 2)
                        );
                    }
                    if (runtime.rolling_samples.size() > kPreviewWindowSamples) {
                        const size_t excess = runtime.rolling_samples.size() - kPreviewWindowSamples;
                        runtime.rolling_samples.erase(
                            runtime.rolling_samples.begin(),
                            runtime.rolling_samples.begin() + static_cast<std::ptrdiff_t>(excess)
                        );
                    }
                    accepted = true;
                } else if (valid_stream_identity(runtime, request)) {
                    runtime.preview_enabled = false;
                    runtime.streamed_accounting_valid = false;
                    runtime.pending_preview.reset();
                    runtime.abort_requested.store(true, std::memory_order_relaxed);
                }
            }
            if (accepted) {
                Frame response = response_frame(request, Operation::AudioAccepted);
                append_u64(response.payload, sequence);
                append_u64(response.payload, watermark);
                write_stream_frame(runtime, response);
            } else {
                write_stream_error(runtime, request, ErrorCategory::Protocol);
            }
            continue;
        }

        if (request.operation == Operation::StreamDecode) {
            PayloadReader reader(request.payload);
            uint64_t revision = 0;
            uint64_t watermark = 0;
            const bool parsed = reader.read_u64(revision) && reader.read_u64(watermark)
                && reader.exhausted();
            bool accepted = false;
            {
                std::lock_guard<std::mutex> lock(runtime.mutex);
                if (parsed && valid_stream_identity(runtime, request)
                    && !runtime.finishing && runtime.preview_enabled
                    && revision > runtime.last_revision
                    && watermark == runtime.total_samples) {
                    const uint64_t rolling_start = runtime.total_samples
                        - static_cast<uint64_t>(runtime.rolling_samples.size());
                    const uint64_t evidence_start = std::max(
                        runtime.last_decode_watermark,
                        rolling_start
                    );
                    const size_t evidence_offset = static_cast<size_t>(
                        evidence_start - rolling_start
                    );
                    std::vector<int16_t> evidence_samples(
                        runtime.rolling_samples.begin()
                            + static_cast<std::ptrdiff_t>(evidence_offset),
                        runtime.rolling_samples.end()
                    );
                    runtime.last_revision = revision;
                    runtime.last_decode_watermark = watermark;
                    runtime.pending_preview = PreviewRequest{
                        request,
                        revision,
                        watermark,
                        runtime.preview_configuration,
                        runtime.rolling_samples,
                        std::move(evidence_samples),
                    };
                    runtime.condition.notify_one();
                    accepted = true;
                }
            }
            if (!accepted) {
                write_stream_error(runtime, request, ErrorCategory::Protocol);
            }
            continue;
        }

        if (request.operation == Operation::StreamFinish) {
            PayloadReader reader(request.payload);
            FinalRequest final_request;
            final_request.frame = request;
            const bool parsed = reader.read_u64(final_request.expected_samples)
                && reader.read_u64(final_request.expected_hash)
                && reader.read_string(final_request.configuration.audio_path)
                && parse_stream_configuration(reader, final_request.configuration)
                && reader.exhausted()
                && !final_request.configuration.audio_path.empty()
                && final_request.configuration.vad_identity == identity.vad;
            bool accepted = false;
            {
                std::lock_guard<std::mutex> lock(runtime.mutex);
                if (parsed && valid_stream_identity(runtime, request)
                    && !runtime.finishing) {
                    final_request.streamed_samples = runtime.total_samples;
                    final_request.streamed_hash = runtime.audio_hash;
                    final_request.streamed_accounting_valid = runtime.streamed_accounting_valid;
                    runtime.finishing = true;
                    runtime.pending_preview.reset();
                    runtime.pending_final = std::move(final_request);
                    runtime.abort_requested.store(true, std::memory_order_relaxed);
                    runtime.condition.notify_one();
                    accepted = true;
                }
            }
            if (!accepted) {
                write_stream_error(runtime, request, ErrorCategory::Protocol);
            }
            continue;
        }

        if (request.operation == Operation::StreamCancel) {
            const bool parsed = request.payload.empty();
            bool accepted = false;
            {
                std::lock_guard<std::mutex> lock(runtime.mutex);
                if (parsed && valid_stream_identity(runtime, request)) {
                    runtime.active = false;
                    runtime.finishing = false;
                    runtime.pending_preview.reset();
                    runtime.pending_final.reset();
                    runtime.rolling_samples.clear();
                    runtime.abort_requested.store(true, std::memory_order_relaxed);
                    accepted = true;
                }
            }
            if (accepted) {
                write_stream_frame(runtime, response_frame(request, Operation::Cancelled));
            } else {
                write_stream_error(runtime, request, ErrorCategory::Protocol);
            }
            continue;
        }

        write_stream_error(runtime, request, ErrorCategory::Protocol);
    }

    {
        std::lock_guard<std::mutex> lock(runtime.mutex);
        runtime.shutdown = true;
        runtime.active = false;
        runtime.pending_preview.reset();
        runtime.pending_final.reset();
        runtime.pending_one_shot.reset();
        runtime.abort_requested.store(true, std::memory_order_relaxed);
        runtime.condition.notify_one();
    }
    worker.join();
    if (shutdown_request.has_value()
        && !write_stream_frame(runtime, response_frame(*shutdown_request, Operation::Stopped))) {
        exit_code = 67;
    }
    free_asr_context(context);
    return exit_code;
}

void start_parent_monitor() {
    const char * raw_parent = std::getenv("STENO_PARENT_PID");
    if (raw_parent == nullptr) {
        return;
    }
    char * end = nullptr;
    const long parsed = std::strtol(raw_parent, &end, 10);
    if (end == raw_parent || *end != '\0' || parsed <= 1) {
        return;
    }
    const pid_t expected_parent = static_cast<pid_t>(parsed);
    std::thread([expected_parent] {
        if (getppid() != expected_parent) {
            _exit(0);
        }

        const int queue = kqueue();
        if (queue < 0) {
            _exit(0);
        }
        struct kevent change = {};
        EV_SET(
            &change,
            static_cast<uintptr_t>(expected_parent),
            EVFILT_PROC,
            EV_ADD | EV_ENABLE | EV_ONESHOT,
            NOTE_EXIT,
            0,
            nullptr
        );
        if (kevent(queue, &change, 1, nullptr, 0, nullptr) < 0
            || getppid() != expected_parent) {
            close(queue);
            _exit(0);
        }

        struct kevent event = {};
        (void) kevent(queue, nullptr, 0, &event, 1, nullptr);
        close(queue);
        _exit(0);
    }).detach();
}

uint16_t requested_protocol_version(int argc, char ** argv) {
    if (argc != 3 || std::strcmp(argv[1], "--protocol-version") != 0) {
        return 0;
    }
    if (std::strcmp(argv[2], "1") == 0) {
        return kVersion1;
    }
    if (std::strcmp(argv[2], "2") == 0) {
        return kVersion2;
    }
    return 0;
}

} // namespace

int main(int argc, char ** argv) {
    const uint16_t protocol_version = requested_protocol_version(argc, argv);
    if (protocol_version == 0) {
        return 64;
    }

    g_observed_backend.store(ObservedBackend::Unknown, std::memory_order_relaxed);
    whisper_log_set(observe_backend_log, nullptr);
    start_parent_monitor();

    Frame load_request;
    if (!read_frame(load_request, protocol_version) || load_request.operation != Operation::Load) {
        return 65;
    }
    PayloadReader load_reader(load_request.payload);
    std::string model_path;
    RuntimeIdentity identity;
    const bool load_parsed = load_reader.read_string(model_path)
        && (protocol_version == kVersion1
            || (load_reader.read_string(identity.runtime)
                && load_reader.read_string(identity.model)
                && load_reader.read_string(identity.vad)))
        && load_reader.exhausted()
        && !model_path.empty()
        && (protocol_version == kVersion1
            || (is_opaque_identity(identity.runtime)
                && is_opaque_identity(identity.model)
                && is_opaque_identity(identity.vad, true)));
    if (!load_parsed) {
        write_error(load_request, ErrorCategory::Protocol);
        return 65;
    }

    whisper_context * context = nullptr;
    try {
        whisper_context_params context_parameters = whisper_context_default_params();
        context_parameters.use_gpu = true;
        context_parameters.flash_attn = true;
        context = whisper_init_from_file_with_params_no_state(model_path.c_str(), context_parameters);
    } catch (...) {
        context = nullptr;
    }
    if (context == nullptr) {
        write_error(load_request, ErrorCategory::ModelLoad);
        return 66;
    }
    record_asr_context_constructed();

    if (const char * attestation = std::getenv("STENO_RUNTIME_BACKEND_ATTESTATION");
        attestation != nullptr && std::strcmp(attestation, "1") == 0) {
        whisper_state * backend_probe = whisper_init_state(context);
        if (backend_probe == nullptr) {
            write_error(load_request, ErrorCategory::ModelLoad);
            free_asr_context(context);
            return 66;
        }
        whisper_free_state(backend_probe);
        const ObservedBackend backend = g_observed_backend.load(std::memory_order_relaxed);
        const char * line = backend == ObservedBackend::Metal
            ? "STENO_BACKEND=metal\n"
            : backend == ObservedBackend::CPU
                ? "STENO_BACKEND=cpu\n"
                : "STENO_BACKEND=unknown\n";
        if (!write_exact(STDERR_FILENO, line, std::strlen(line))) {
            free_asr_context(context);
            return 67;
        }
    }

    Frame ready = response_frame(load_request, Operation::Ready);
    if (protocol_version == kVersion2) {
        append_identity_payload(ready.payload, identity);
    }
    if (!write_frame(ready)) {
        free_asr_context(context);
        return 67;
    }

    return protocol_version == kVersion1
        ? run_version_1(context)
        : run_version_2(context, load_request, identity);
}
