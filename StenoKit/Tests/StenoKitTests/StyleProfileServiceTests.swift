import Testing
@testable import StenoKit

@Test("Remote desktop fallback does not silently enable aggressive filler cleanup")
func remoteDesktopFallbackUsesBalancedFillerPolicy() async {
    let service = StyleProfileService()
    let profile = await service.resolve(
        for: AppContext(
            bundleIdentifier: "com.example.remote",
            appName: "Remote",
            isRemoteDesktop: true
        )
    )

    #expect(profile.fillerPolicy == .balanced)
}

@Test("Explicit app profile may opt into aggressive filler cleanup")
func explicitAppProfileMayUseAggressiveFillerPolicy() async {
    let bundleID = "com.example.remote"
    let explicit = StyleProfile(
        name: "Explicit Aggressive",
        tone: .concise,
        structureMode: .paragraph,
        fillerPolicy: .aggressive,
        commandPolicy: .transform
    )
    let service = StyleProfileService(appProfiles: [bundleID: explicit])

    let resolved = await service.resolve(
        for: AppContext(
            bundleIdentifier: bundleID,
            appName: "Remote",
            isRemoteDesktop: true
        )
    )

    #expect(resolved == explicit)
}

@Test("A new override for an app starts from what that app gets without one")
func builtInProfileMatchesWhatTheAppGets() async {
    let global = StyleProfile(name: "Mine", tone: .natural, structureMode: .bullets, fillerPolicy: .aggressive, commandPolicy: .transform)
    let service = StyleProfileService(globalProfile: global)
    for bundleID in ["com.apple.dt.Xcode", "com.apple.Notes", "com.vmware.horizon"] {
        let app = AppContext.classified(bundleIdentifier: bundleID, appName: "")
        #expect(StyleProfileService.builtIn(for: app, global: global) == (await service.resolve(for: app)), "\(bundleID)")
    }
    let xcode = AppContext.classified(bundleIdentifier: "com.apple.dt.Xcode", appName: "Xcode")
    #expect(StyleProfileService.builtIn(for: xcode, global: global).commandPolicy == .passthrough)
}
