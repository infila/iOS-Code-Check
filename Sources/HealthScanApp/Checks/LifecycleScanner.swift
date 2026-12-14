import Foundation

struct SceneConfiguration: Codable, Hashable {
    var role: String
    var delegate: String?
    var sceneClass: String?
    var storyboard: String?
}

struct ScenePlist: Codable, Hashable {
    var manifestPresent: Bool
    var configurations: [SceneConfiguration]
    var issues: [String]

    static func read(_ plist: [String: Any]) -> ScenePlist {
        var result = ScenePlist(manifestPresent: plist["UIApplicationSceneManifest"] != nil, configurations: [], issues: [])
        guard let value = plist["UIApplicationSceneManifest"] else { return result }
        guard let manifest = value as? [String: Any] else { result.issues.append(LifecycleScanner.message("manifest_type")); return result }
        guard let value = manifest["UISceneConfigurations"] else { return result }
        guard let roles = value as? [String: Any] else { result.issues.append(LifecycleScanner.message("roles_type")); return result }
        // Only the application scene role participates in this presence/enabling check.
        guard let value = roles["UIWindowSceneSessionRoleApplication"] else { return result }
        guard let entries = value as? [[String: Any]] else { result.issues.append(LifecycleScanner.message("entries_type")); return result }
        for entry in entries {
            for key in ["UISceneDelegateClassName", "UISceneClassName", "UISceneStoryboardFile"] {
                if let value = entry[key], !(value is String) { result.issues.append(L10n.format("scene.field_type", key)) }
            }
            result.configurations.append(SceneConfiguration(role: "UIWindowSceneSessionRoleApplication",
                delegate: entry["UISceneDelegateClassName"] as? String, sceneClass: entry["UISceneClassName"] as? String,
                storyboard: entry["UISceneStoryboardFile"] as? String))
        }
        return result
    }
}

/// Captured from the matching successful build before temporary products are removed.
struct SceneBuildEvidence: Codable, Hashable {
    var platform: String?
    var moduleName: String?
    var plistPath: String?
    var snapshotPath: String?
    var plist: ScenePlist?
    var buildSucceeded: Bool
}

enum SceneValidationState: String, Codable, Hashable {
    case pending, present, missing, notApplicable = "not_applicable"
    var title: String { LifecycleScanner.message("state." + rawValue) }
}

struct LifecycleAssessment: Codable, Hashable {
    var platform: String? = nil
    var configurationSource: String = LifecycleScanner.message("source.unknown")
    var sceneState: SceneValidationState = .pending
    var enabledState: SceneValidationState = .pending
}

enum LifecycleScanner {
    static func message(_ suffix: String) -> String {
        let key = "scene." + suffix
        return L10n.text(key)
    }

    /// Compact review subitem; detailed states, provenance and basis stay in JSON.
    static func conciseDescriptions(for check: CheckResult) -> [String] {
        let rows = check.targetResults.filter { $0.result.status != .notApplicable }
        if rows.isEmpty { return [conciseDescription(for: check)] }
        return rows.map { row in
            let description = conciseDescription(for: row.result)
            return rows.count == 1 ? description : L10n.format("scene.concise.target", row.targetName, description)
        }
    }

    private static func conciseDescription(for check: CheckResult) -> String {
        let state: String
        switch check.status {
        case .notApplicable: state = message("state.not_applicable")
        case .notFound: state = message("concise.enabled")
        case .riskFound:
            state = message(check.lifecycle?.sceneState == .missing ? "state.missing" : "state.disabled")
        default:
            state = message(check.lifecycle?.sceneState == .present ? "concise.enabled_pending" : "state.pending")
        }
        var text = L10n.format("scene.concise.result", state)
        if check.status == .riskFound {
            text += message(check.lifecycle?.platform == "catalyst" ? "concise.catalyst_reason" : "concise.reason")
        }
        return text
    }

    static func scan(_ context: ScanContext, evidence: StaticEvidenceIndex, build: SceneBuildEvidence? = nil) throws -> [CheckResult] {
        try context.operation?.checkpoint()
        var check = context.pendingCheck(id: "SCENE-01", group: .lifecycle,
            title: L10n.text("lifecycle.title"), impact: L10n.text("lifecycle.impact"),
            url: "https://developer.apple.com/documentation/uikit/uiscene",
            missing: [], action: message("action"))
        check.checkedScope = message("checked_scope")
        check.uncoveredScope = [message("limitations")]
        var result = LifecycleAssessment()
        guard let target = context.summary.selectedTarget, let config = context.summary.selectedConfiguration else {
            check.summary = message("target_missing"); check.missingInputs = [check.summary]
            check.lifecycle = result
            return [check]
        }
        result.platform = platform(config, build: build)
        let app = target.productType.hasPrefix("com.apple.product-type.application")
        let nonApp = target.productType.contains("extension") || target.productType.contains("library")
            || target.productType.contains("framework") || target.productType.contains("test") || target.productType == "com.apple.product-type.tool"
        if nonApp || (app && ["appkit", "watchos"].contains(result.platform ?? "")) {
            result.sceneState = .notApplicable; result.enabledState = .notApplicable
            check.status = .notApplicable
            check.summary = message(nonApp ? "not_app" : "not_uikit_platform")
            check.lifecycle = result
            return [check]
        }
        let member = context.summary.membership.targets.first { $0.id == target.id }
        let ownedFiles = Set(member?.files.compactMap(\.file) ?? [])
        var scoped = context
        scoped.files = context.files.filter { ownedFiles.contains($0) }
        let files = try evidence.lifecycleSources(in: scoped)
        let types = files.flatMap(\.types)
        let scenes = types.filter { type in
            LifecycleSource.conforms(type, to: "UISceneDelegate", in: types)
                || LifecycleSource.conforms(type, to: "UIWindowSceneDelegate", in: types)
                || LifecycleSource.conforms(type, to: "UIScene", in: types)
                || LifecycleSource.conforms(type, to: "UIWindowScene", in: types)
                || (files.contains { file in file.path == type.file && file.importsSwiftUI } && (
                    LifecycleSource.conforms(type, to: "Scene", in: types)
                    || (type.isEntry && type.hasSceneBody && LifecycleSource.conforms(type, to: "App", in: types)
                        && !files.contains(where: \.shadowsApp))))
        }
        let knownScenes = scenes.filter { type in
            !type.conditional && member?.files.contains { $0.file == type.file && $0.conditions.isEmpty } == true
        }
        for type in scenes {
            check.evidence.append(ScanEvidence(file: type.file, lines: [type.line], kind: "scene_type",
                detail: L10n.format("scene.type", type.name)))
        }
        let complete = member.map {
            $0.resourceInventoryComplete && $0.conditions.isEmpty && $0.scopeConditions.isEmpty && $0.issues.isEmpty
                && !$0.files.contains { !$0.conditions.isEmpty }
        } ?? false
        // Absence is an observation of this scan, independent of dependency or
        // resource inventory completeness. A declaration we did find but cannot
        // associate with this configuration still retains its uncertainty.
        result.sceneState = !knownScenes.isEmpty ? .present : (scenes.isEmpty ? .missing : .pending)
        let sourcePlist = declaredPlist(context, config: config)
        let generated = build?.buildSucceeded == true && build?.plist != nil
        let plist = generated ? build?.plist : sourcePlist.value
        result.configurationSource = message(generated ? "source.generated" : (sourcePlist.path == nil ? "source.unknown" : "source.declared"))
        if let file = generated ? (build?.snapshotPath ?? build?.plistPath) : sourcePlist.path {
            check.evidence.append(ScanEvidence(file: file, kind: generated ? "scene_generated_plist" : "scene_declared_plist", detail: result.configurationSource))
        }
        if let plist {
            let module = generated ? build?.moduleName : config.declaredSettings["PRODUCT_MODULE_NAME"]
            let swiftUIApp = knownScenes.contains {
                $0.isEntry && $0.hasSceneBody && LifecycleSource.conforms($0, to: "App", in: types)
            }
            var linked = false
            for configuration in plist.configurations {
                try context.operation?.checkpoint()
                if [configuration.delegate, configuration.sceneClass].compactMap({ $0 }).contains(where: { raw in
                    knownScenes.contains { matches(raw, type: $0.name, module: module) }
                }) { linked = true }
                if let storyboard = configuration.storyboard, !storyboard.isEmpty {
                    let filename = storyboard.hasSuffix(".storyboard") ? storyboard : storyboard + ".storyboard"
                    let resources = member?.files.filter { $0.phaseKind == "resources" && $0.conditions.isEmpty }.compactMap(\.file) ?? []
                    for file in resources where (file as NSString).lastPathComponent == filename && context.contents[file] != nil {
                        linked = true; result.sceneState = .present
                        check.evidence.append(ScanEvidence(file: file, kind: "scene_storyboard", detail: message("storyboard")))
                    }
                }
            }
            if !plist.issues.isEmpty {
                check.missingInputs += plist.issues
            } else if !plist.manifestPresent {
                result.enabledState = .missing
            } else if linked || swiftUIApp {
                // SwiftUI owns its scene configuration; no user SceneDelegate is required.
                result.enabledState = .present
            } else if plist.configurations.isEmpty || (complete && scenes.allSatisfy { !$0.conditional }) {
                result.enabledState = .missing
            }
        } else { check.missingInputs.append(message("plist_missing")) }
        if !app || result.platform == nil {
            check.missingInputs.append(message("platform_missing"))
        }
        if app && (result.sceneState == .missing || result.enabledState == .missing) {
            check.status = .riskFound; check.severity = .warning
        } else if app && result.platform != nil && result.sceneState == .present && result.enabledState == .present {
            check.status = .notFound
        }
        if result.sceneState == .pending { check.missingInputs.append(message("presence_pending")) }
        if result.enabledState == .pending { check.missingInputs.append(message("enabled_pending")) }
        check.summary = L10n.format("scene.summary", result.sceneState.title,
            result.enabledState == .missing ? message("state.disabled") : result.enabledState.title)
        if check.status == .riskFound {
            check.summary += "\n" + message(result.platform == "catalyst" ? "missing_reason_catalyst" : "missing_reason")
            check.basis = [
                RuleBasis(source: message("submission_basis"), url: "https://developer.apple.com/app-store/submitting/",
                    verifiedOn: "2026-11-16", effectiveTime: "2027-04", datePrecision: "month"),
                RuleBasis(source: message("lifecycle_basis"), url: "https://developer.apple.com/documentation/uikit/transitioning-to-the-uikit-scene-based-life-cycle",
                    verifiedOn: "2026-11-16", effectiveTime: nil, datePrecision: nil)
            ]
        }
        check.lifecycle = result
        return [check]
    }

    private static func matches(_ raw: String, type: String, module: String?) -> Bool {
        let name = raw.replacingOccurrences(of: "$(PRODUCT_MODULE_NAME).", with: "")
            .replacingOccurrences(of: "${PRODUCT_MODULE_NAME}.", with: "")
        let parts = name.split(separator: ".").map(String.init)
        return parts == [type] || (parts.count == 2 && parts[0] == module && parts[1] == type)
    }

    private static func platform(_ config: TargetConfiguration, build: SceneBuildEvidence?) -> String? {
        if build?.buildSucceeded == true, let platform = build?.platform { return platform }
        guard !config.declaredSettings.keys.contains(where: { $0.contains("[") }) else { return nil }
        // A literal SDK declaration can identify the platform even when CocoaPods
        // supplies an xcconfig. This does not claim to resolve all build settings.
        let sdk = config.declaredSettings["SDKROOT"] ?? config.declaredSettings["SUPPORTED_PLATFORMS"] ?? ""
        if sdk.contains("$(") || sdk.contains("${") { return nil }
        if sdk.contains("iphone") { return "ios" }
        if sdk.contains("appletv") { return "tvos" }
        if sdk.contains("xros") { return "visionos" }
        if sdk.contains("watch") { return "watchos" }
        if sdk.contains("macos") {
            guard config.baseConfigurationReferences.isEmpty else { return nil }
            if config.declaredSettings["SDK_VARIANT"] == "maccatalyst" || config.declaredSettings["IS_MACCATALYST"] == "YES"
                || config.declaredSettings["EFFECTIVE_PLATFORM_NAME"] == "-maccatalyst" { return "catalyst" }
            return config.declaredSettings["SUPPORTS_MACCATALYST"] == "YES" ? nil : "appkit"
        }
        return nil
    }
    private static func declaredPlist(_ context: ScanContext, config: TargetConfiguration) -> (path: String?, value: ScenePlist?) {
        guard let target = context.summary.selectedTarget, let declared = config.declaredSettings["INFOPLIST_FILE"],
              !declared.contains("$("), !declared.contains("${") else { return (nil, nil) }
        let directory = ((target.projectFile as NSString).deletingLastPathComponent as NSString).deletingLastPathComponent
        let url = declared.hasPrefix("/") ? URL(fileURLWithPath: declared) : context.request.root.appendingPathComponent(directory).appendingPathComponent(declared)
        guard let path = context.files.first(where: { context.request.root.appendingPathComponent($0).standardizedFileURL == url.standardizedFileURL }),
              let plist = context.plist(at: path) else { return (nil, nil) }
        return (path, ScenePlist.read(plist))
    }
}
