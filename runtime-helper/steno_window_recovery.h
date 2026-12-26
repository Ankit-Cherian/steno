// Detection of decoded windows that lost the speech they hold.
//
// whisper.cpp decodes the prepared audio in windows of up to 30 s and
// conditions each window on the text decoded for the previous one. A recording
// longer than one window is decoded with timestamps, so the next window starts
// where the text stopped. A shorter one is decoded without them. Three failures
// remain, and nothing inside whisper.cpp notices any of them:
//
// - A repetition loop. The decoder repeats a phrase and then ends the window
//   early. Its entropy check only looks at the last 32 tokens, and repeated
//   text is cheap under the decoder's own context, so a loop that is followed
//   by a few ordinary words, or that stops on its own, passes every fallback
//   threshold. The speech after the loop is never decoded.
// - A collapsed window. The decoder copies the previous window's text, or
//   ends after a few words, for a window full of speech. Once one window
//   degenerates, the next window is conditioned on the degenerate text and
//   usually degenerates too, so the rest of a long dictation can collapse
//   into copies of one phrase.
// - A skipped opening. Conditioned on the prompt or on the previous window's
//   text, the decoder starts at a later sentence and never writes the first
//   ones. The rest of the window reads well, so no rule about its text sees it.
//
// The runtime helper classifies every decoded window with the rules below and
// decodes a defective window again without the previous window's text, in short
// pieces unless only its opening is missing. The recovered text replaces the
// window only when it is clearly better by the same rules, so a window whose
// speech really repeats keeps its original text.
//
// Everything in this header is pure: no whisper state and no I/O. The runtime
// helper and the unit tests compile the identical rules.

#ifndef STENO_WINDOW_RECOVERY_H
#define STENO_WINDOW_RECOVERY_H

#include <algorithm>
#include <cstddef>
#include <cstdint>
#include <set>
#include <string>
#include <vector>

namespace steno {

// Frozen decision constants, calibrated on final decodes of 124 recordings
// (read, meeting and synthesized speech from 2 s to 5 min, including six
// multi-window dictations) with Large V3 Turbo and small.en and three request
// prompts, decoded the way the app decodes them.
//
// A repetition loop is a phrase repeated back to back at least
// kLoopMinimumRepeats times covering at least kLoopMinimumRepeatedWords words.
// The measured loops repeated a 2 to 10 word phrase 3 to 9 times, 12 to 90
// words in all. In windows that were not defective the longest back-to-back
// repetition was 9 words; speech repeats short phrases ("no, no, no",
// "Terms, Terms, Terms") well below the rule. A phrase deliberately spoken
// three times can reach it, and the replacement rule below keeps it.
constexpr size_t kLoopMinimumRepeats = 3;
constexpr size_t kLoopMinimumRepeatedWords = 12;
constexpr size_t kLoopMaximumPhraseWords = 32;

// A window copies the previous window when at least kMinimumCopiedFraction of
// its kCopiedPhraseWords-word phrases also occur in the previous window's
// text. Measured copying windows shared 50 to 100 percent of their phrases
// with the window before; consecutive windows that were not defective shared
// at most 11 percent.
constexpr size_t kCopiedPhraseWords = 4;
constexpr double kMinimumCopiedFraction = 0.5;

// A window misses speech when it yields fewer than kMinimumWordsPerSecond
// words per second of prepared audio. With voice activity detection the
// prepared audio has its silence removed. Measured collapsed windows yielded
// 0.03 to 0.9 words per second and their recovered decodes 2.3 to 3.5. Other
// full windows yielded 1.7 to 3.9 on Large V3 Turbo. Some small.en windows
// yielded 1.0 to 1.3; those inspected had ended early, which this rule does
// not catch, and raising it would decode slow but complete speech twice.
// Windows shorter than kMinimumSparseWindowSeconds, such as most final
// windows, are never judged sparse.
constexpr double kMinimumWordsPerSecond = 1.0;
constexpr double kMinimumSparseWindowSeconds = 5.0;

// A recovered window replaces a sparse or copying window only when it holds at
// least kMinimumRecoveredWordGain more words and at least
// kMinimumRecoveredWordRatio times as many words, so a few words decoded from
// noise never replace a short window. A loop is replaced when the recovered
// text is not itself a loop and keeps at least kMinimumLoopRecoveryRatio of the
// words the looping window holds once its repeats are collapsed. A repetition
// that was really spoken is heard again by the recovery decode, so the window
// keeps its original text.
constexpr size_t kMinimumRecoveredWordGain = 8;
constexpr double kMinimumRecoveredWordRatio = 1.5;
constexpr double kMinimumLoopRecoveryRatio = 0.9;

// A skipped opening is found by decoding the first few words of the window
// again with no text in front of the audio. A window opens properly when
// kOpeningPhraseWords words in a row near its start are heard at about the same
// place, and has skipped its opening when at least kMinimumSkippedWords more
// words are heard first. The two decodes can spell a number or a name
// differently ("312" or "3-1-2"), so the shared words may start up to
// kOpeningSlackWords into the window. On four 20 and 30 minute dictations this
// found all five windows known to have skipped speech, 15 to 23 words each.
constexpr size_t kOpeningPhraseWords = 3;
constexpr size_t kOpeningSlackWords = 12;
constexpr size_t kMinimumSkippedWords = 3;
constexpr int kMaximumOpeningTokens = 24;
// The new decode can lose words too, so it replaces the window only when it
// keeps at least this share of what the window holds, in the same order.
constexpr double kMinimumKeptFraction = 0.85;
// The window before may already hold the opening. Then nothing is missing.
constexpr double kAlreadyWrittenFraction = 0.6;

enum class WindowDefect {
    None,
    RepetitionLoop,
    CopiesPreviousWindow,
    MissingSpeech,
};

inline const char * window_defect_name(WindowDefect defect) {
    switch (defect) {
    case WindowDefect::None: return "none";
    case WindowDefect::RepetitionLoop: return "loop";
    case WindowDefect::CopiesPreviousWindow: return "copy";
    case WindowDefect::MissingSpeech: return "sparse";
    }
    return "none";
}

// Words for comparison: ASCII letters and digits are lowercased, apostrophes
// stay inside words, other ASCII bytes separate words, and bytes of multi-byte
// characters belong to the word they appear in.
inline std::vector<std::string> comparison_words(const std::string & text) {
    std::vector<std::string> output;
    std::string current;
    for (const char character : text) {
        const unsigned char byte = static_cast<unsigned char>(character);
        if (byte >= 'A' && byte <= 'Z') {
            current.push_back(static_cast<char>(byte - 'A' + 'a'));
        } else if ((byte >= 'a' && byte <= 'z') || (byte >= '0' && byte <= '9')
            || byte == '\'' || byte >= 0x80) {
            current.push_back(static_cast<char>(byte));
        } else if (!current.empty()) {
            output.push_back(current);
            current.clear();
        }
    }
    if (!current.empty()) {
        output.push_back(current);
    }
    return output;
}

// True when the text has Chinese, Japanese, Thai, Lao, Khmer or Myanmar
// characters. Those languages don't put spaces between words, so
// comparison_words returns whole sentences, and counting or matching them says
// nothing. The checks that add words leave such text alone.
inline bool runs_words_together(const std::string & text) {
    for (size_t index = 0; index + 2 < text.size(); ++index) {
        const auto byte = [&](size_t offset) {
            return static_cast<uint32_t>(static_cast<unsigned char>(text[index + offset]));
        };
        if (byte(0) >= 0xF0 && index + 3 < text.size()) {
            const uint32_t point = ((byte(0) & 0x07) << 18) | ((byte(1) & 0x3F) << 12) | ((byte(2) & 0x3F) << 6)
                | (byte(3) & 0x3F);
            if (point >= 0x20000 && point < 0x32000) {
                return true;
            }
        } else if (byte(0) >= 0xE0 && byte(0) < 0xF0) {
            const uint32_t point = ((byte(0) & 0x0F) << 12) | ((byte(1) & 0x3F) << 6) | (byte(2) & 0x3F);
            if ((point >= 0x0E00 && point < 0x0F00) || (point >= 0x1000 && point < 0x10A0)
                || (point >= 0x1780 && point < 0x1800) || (point >= 0x3040 && point < 0x3100)
                || (point >= 0x3400 && point < 0xA000) || (point >= 0xF900 && point < 0xFB00)) {
                return true;
            }
        }
    }
    return false;
}

// The longest run of one phrase repeated back to back.
struct Repetition {
    size_t start = 0;
    size_t phrase_words = 0;
    size_t repeats = 0;

    size_t repeated_words() const { return phrase_words * repeats; }
};

inline Repetition longest_repetition(const std::vector<std::string> & words) {
    Repetition best;
    const size_t maximum_phrase = std::min(kLoopMaximumPhraseWords, words.size() / 2);
    for (size_t phrase = 1; phrase <= maximum_phrase; ++phrase) {
        for (size_t start = 0; start + 2 * phrase <= words.size(); ++start) {
            size_t repeats = 1;
            while (start + (repeats + 1) * phrase <= words.size()
                && std::equal(
                    words.begin() + static_cast<std::ptrdiff_t>(start),
                    words.begin() + static_cast<std::ptrdiff_t>(start + phrase),
                    words.begin() + static_cast<std::ptrdiff_t>(start + repeats * phrase))) {
                ++repeats;
            }
            if (repeats >= 2 && phrase * repeats > best.repeated_words()) {
                best.start = start;
                best.phrase_words = phrase;
                best.repeats = repeats;
            }
        }
    }
    return best;
}

inline bool is_repetition_loop(const Repetition & repetition) {
    return repetition.repeats >= kLoopMinimumRepeats
        && repetition.repeated_words() >= kLoopMinimumRepeatedWords;
}

// Words a looping window holds once its longest repetition is collapsed to
// one copy.
inline size_t words_without_repeats(const std::vector<std::string> & words) {
    const Repetition repetition = longest_repetition(words);
    if (repetition.repeats < 2) {
        return words.size();
    }
    return words.size() - (repetition.repeats - 1) * repetition.phrase_words;
}

// The share of a window's phrases that also occur in the previous window.
inline double copied_fraction(
    const std::vector<std::string> & words,
    const std::vector<std::string> & previous
) {
    if (words.size() < kCopiedPhraseWords || previous.size() < kCopiedPhraseWords) {
        return 0.0;
    }
    std::set<std::vector<std::string>> earlier;
    for (size_t index = 0; index + kCopiedPhraseWords <= previous.size(); ++index) {
        earlier.emplace(
            previous.begin() + static_cast<std::ptrdiff_t>(index),
            previous.begin() + static_cast<std::ptrdiff_t>(index + kCopiedPhraseWords)
        );
    }
    size_t shared = 0;
    const size_t phrases = words.size() - kCopiedPhraseWords + 1;
    for (size_t index = 0; index < phrases; ++index) {
        const std::vector<std::string> phrase(
            words.begin() + static_cast<std::ptrdiff_t>(index),
            words.begin() + static_cast<std::ptrdiff_t>(index + kCopiedPhraseWords)
        );
        if (earlier.count(phrase) != 0) {
            ++shared;
        }
    }
    return static_cast<double>(shared) / static_cast<double>(phrases);
}

// How many phrases of a text it already used earlier.
inline size_t repeated_phrases(const std::vector<std::string> & words) {
    std::set<std::vector<std::string>> earlier;
    size_t repeated = 0;
    for (size_t index = 0; index + kCopiedPhraseWords <= words.size(); ++index) {
        const auto start = words.begin() + static_cast<std::ptrdiff_t>(index);
        repeated += earlier.emplace(start, start + static_cast<std::ptrdiff_t>(kCopiedPhraseWords)).second ? 0 : 1;
    }
    return repeated;
}

// How many words two texts share in the same order.
inline size_t common_words(const std::vector<std::string> & first, const std::vector<std::string> & second) {
    std::vector<size_t> row(second.size() + 1, 0);
    for (const std::string & word : first) {
        size_t diagonal = 0;
        for (size_t index = 0; index < second.size(); ++index) {
            const size_t above = row[index + 1];
            row[index + 1] = word == second[index] ? diagonal + 1 : std::max(above, row[index]);
            diagonal = above;
        }
    }
    return row.back();
}

// How many of the `heard` words come before the window's own opening, or all of
// them when the opening isn't among them.
struct Opening {
    bool found = false;
    size_t words_before = 0;
    // Where the shared words start in each text.
    size_t heard_at = 0;
    size_t window_at = 0;
};

inline Opening locate_opening(const std::vector<std::string> & heard, const std::vector<std::string> & window) {
    const size_t phrase = std::min(kOpeningPhraseWords, window.size());
    for (size_t position = 0; phrase > 0 && position + phrase <= heard.size(); ++position) {
        for (size_t slack = 0; slack <= kOpeningSlackWords && slack + phrase <= window.size(); ++slack) {
            if (std::equal(
                    heard.begin() + static_cast<std::ptrdiff_t>(position),
                    heard.begin() + static_cast<std::ptrdiff_t>(position + phrase),
                    window.begin() + static_cast<std::ptrdiff_t>(slack))) {
                return {true, position > slack ? position - slack : 0, position, slack};
            }
        }
    }
    return {false, heard.size(), heard.size(), 0};
}

// How many words at the start of a text only say the end of `previous` again.
inline size_t repeated_start(const std::vector<std::string> & words, const std::vector<std::string> & previous) {
    for (size_t count = std::min({words.size(), previous.size(), kCopiedPhraseWords * 2}); count >= 2; --count) {
        if (std::equal(
                words.begin(), words.begin() + static_cast<std::ptrdiff_t>(count),
                previous.end() - static_cast<std::ptrdiff_t>(count))) {
            return count;
        }
    }
    return 0;
}

inline bool already_written(const std::vector<std::string> & opening, const std::vector<std::string> & previous) {
    const size_t tail = std::min(previous.size(), opening.size() + kMinimumRecoveredWordGain);
    return !opening.empty()
        && static_cast<double>(common_words(opening, {previous.end() - static_cast<std::ptrdiff_t>(tail), previous.end()}))
            >= kAlreadyWrittenFraction * static_cast<double>(opening.size());
}

// True when a decode with no text in front of it heard words that neither this
// window nor the one before it holds.
inline bool skips_opening(
    const std::vector<std::string> & heard,
    const std::vector<std::string> & window,
    const std::vector<std::string> & previous
) {
    if (window.empty()) {
        return false;
    }
    const size_t skipped = locate_opening(heard, window).words_before;
    return skipped >= kMinimumSkippedWords
        && !already_written({heard.begin(), heard.begin() + static_cast<std::ptrdiff_t>(skipped)}, previous);
}

// True when `recovered` is speech that comes before everything in `original`:
// they share no phrase and few words, and another decode of the same audio
// heard the same thing. Timestamps can put a window's text on later audio.
inline bool comes_before(
    const std::vector<std::string> & recovered,
    const std::vector<std::string> & original,
    const std::vector<std::string> & confirmation
) {
    const auto shared = [](const std::vector<std::string> & first, const std::vector<std::string> & second) {
        const size_t shorter = std::min(first.size(), second.size());
        return shorter == 0 ? 0.0
                            : static_cast<double>(common_words(first, second)) / static_cast<double>(shorter);
    };
    return recovered.size() >= kMinimumRecoveredWordGain && confirmation.size() >= kMinimumRecoveredWordGain
        && shared(recovered, confirmation) >= kMinimumKeptFraction
        && copied_fraction(recovered, original) == 0.0
        && shared(recovered, original) < kMinimumCopiedFraction;
}

// Classifies one decoded window. `previous` is the text decoded for the window
// before it, which conditioned this window, or empty when there was none.
inline WindowDefect classify_window(
    const std::vector<std::string> & words,
    const std::vector<std::string> & previous,
    double window_seconds
) {
    if (is_repetition_loop(longest_repetition(words))) {
        return WindowDefect::RepetitionLoop;
    }
    if (copied_fraction(words, previous) >= kMinimumCopiedFraction) {
        return WindowDefect::CopiesPreviousWindow;
    }
    if (window_seconds >= kMinimumSparseWindowSeconds
        && static_cast<double>(words.size()) < kMinimumWordsPerSecond * window_seconds) {
        return WindowDefect::MissingSpeech;
    }
    return WindowDefect::None;
}

// True when the recovered decode of a defective window should replace it.
// `previous` is the text decoded for the window before it and `prompt` is the
// text that conditioned the first recovery piece (empty when it had none). The
// decoder can answer a piece of near-silent audio by repeating its prompt, so
// a recovery that copies either of them is the copy defect again and never
// replaces the window.
inline bool recovery_replaces(
    WindowDefect defect,
    const std::vector<std::string> & original,
    const std::vector<std::string> & recovered,
    const std::vector<std::string> & previous,
    const std::vector<std::string> & prompt
) {
    if (defect == WindowDefect::None || recovered.empty()
        || is_repetition_loop(longest_repetition(recovered))
        || copied_fraction(recovered, previous) >= kMinimumCopiedFraction
        || copied_fraction(recovered, prompt) >= kMinimumCopiedFraction) {
        return false;
    }
    if (defect == WindowDefect::RepetitionLoop) {
        return static_cast<double>(recovered.size())
            >= kMinimumLoopRecoveryRatio * static_cast<double>(words_without_repeats(original));
    }
    return recovered.size() >= original.size() + kMinimumRecoveredWordGain
        && static_cast<double>(recovered.size())
            >= kMinimumRecoveredWordRatio * static_cast<double>(original.size());
}

// True when a new decode of a window that skipped its opening should replace it:
// it has words before the window's own opening that the window before doesn't
// hold, nearly everything the window held is still in it or in the window
// after, and it says nothing twice.
inline bool opening_restored(
    const std::vector<std::string> & original,
    const std::vector<std::string> & recovered,
    const std::vector<std::string> & previous,
    const std::vector<std::string> & following
) {
    if (!skips_opening(recovered, original, previous)
        || copied_fraction(recovered, previous) >= kMinimumCopiedFraction
        || copied_fraction(recovered, following) >= kMinimumCopiedFraction
        || repeated_phrases(recovered) >= repeated_phrases(original) + kCopiedPhraseWords) {
        return false;
    }
    std::vector<std::string> kept = recovered;
    kept.insert(kept.end(), following.begin(), following.end());
    return static_cast<double>(common_words(original, kept))
        >= kMinimumKeptFraction * static_cast<double>(original.size());
}

// True when two texts open with the same words, however they are split or
// spelled out ("1124" and "1-1-2-4"). `window` may have up to two words more in
// front, too few to call them skipped.
inline bool opens_alike(const std::vector<std::string> & decoded, const std::vector<std::string> & window) {
    const auto letters = [](const std::vector<std::string> & words, size_t from, size_t until) {
        std::string joined;
        for (size_t index = from; index < until; ++index) {
            joined += words[index];
        }
        return joined;
    };
    if (decoded.size() < kOpeningPhraseWords) {
        return false;
    }
    const std::string heard = letters(decoded, 0, decoded.size());
    for (size_t extra = 0; extra < kMinimumSkippedWords && extra + kOpeningPhraseWords <= window.size(); ++extra) {
        const std::string opening = letters(window, extra, window.size());
        const size_t phrase = std::max(
            letters(decoded, 0, kOpeningPhraseWords).size(),
            letters(window, extra, extra + kOpeningPhraseWords).size());
        if (heard.compare(0, phrase, opening, 0, phrase) == 0) {
            return true;
        }
    }
    return false;
}

// True when a full new decode shows that a window flagged as skipping its
// opening skipped nothing, so there is no need to decode it again. The decode
// must open like the window and hold nearly all of it. That is not enough: it
// can have skipped the same speech. So the first `heard` words, which raised the
// flag, must also be in the decode, or be one phrase over and over.
inline bool is_false_alarm(
    const std::vector<std::string> & heard,
    const std::vector<std::string> & window,
    const std::vector<std::string> & decoded
) {
    const auto holds = [&](const std::vector<std::string> & words) {
        return static_cast<double>(common_words(words, decoded))
            >= kMinimumKeptFraction * static_cast<double>(words.size());
    };
    const Repetition repetition = longest_repetition(heard);
    const bool only_repeats = is_repetition_loop(repetition)
        && heard.size() - repetition.repeated_words() < kMinimumSkippedWords;
    return opens_alike(decoded, window) && holds(window) && !heard.empty() && (only_repeats || holds(heard));
}

// Piece boundaries for decoding one window again. Each piece ends at the
// quietest `frame` samples, by sum of squares, in the second half of the
// `maximum_piece` samples that follow its start, so pieces start at pauses
// where the audio has any. A remainder shorter than `minimum_tail` joins the
// previous piece instead of becoming a piece of its own.
inline std::vector<std::pair<size_t, size_t>> recovery_pieces(
    const float * samples,
    size_t count,
    size_t maximum_piece,
    size_t frame,
    size_t minimum_tail
) {
    std::vector<std::pair<size_t, size_t>> pieces;
    if (count == 0 || maximum_piece == 0 || frame == 0) {
        return pieces;
    }
    const size_t step = std::max<size_t>(1, frame / 2);
    size_t start = 0;
    while (count - start > maximum_piece) {
        const size_t lower = start + maximum_piece / 2;
        const size_t upper = start + maximum_piece;
        size_t cut = upper;
        double quietest = -1.0;
        for (size_t position = lower; position + frame <= upper; position += step) {
            double energy = 0.0;
            for (size_t index = position; index < position + frame; ++index) {
                energy += static_cast<double>(samples[index]) * static_cast<double>(samples[index]);
            }
            if (quietest < 0.0 || energy < quietest) {
                quietest = energy;
                cut = position + frame / 2;
            }
        }
        pieces.emplace_back(start, cut);
        start = cut;
    }
    if (!pieces.empty() && count - start < minimum_tail) {
        pieces.back().second = count;
    } else {
        pieces.emplace_back(start, count);
    }
    return pieces;
}

} // namespace steno

#endif
