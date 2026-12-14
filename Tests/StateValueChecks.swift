import Foundation

enum StateValueChecks {
    enum Failure: Error { case assertion(String) }

    static func run(translated: Bool = false) throws {
        func expect(_ value: @autoclosure () -> Bool, _ message: String) throws {
            if !value() { throw Failure.assertion(message) }
        }
        let encoder = JSONEncoder(), decoder = JSONDecoder()
        func values<Value: Codable & Equatable>(_ states: [Value], _ expected: [String]) throws {
            try expect(states.count == expected.count, "Every state needs an explicit schema value")
            for (state, text) in zip(states, expected) {
                let data = try encoder.encode(state)
                let stored = try decoder.decode(String.self, from: data)
                let restored = try decoder.decode(Value.self, from: data)
                try expect(stored == text && restored == state, "State encoding and decoding preserve schema v9: " + text)
            }
        }
        try values(BuildStatus.allCases, ["未执行", "成功", "失败", "编译未通过", "取消", "记录不完整（结束状态未知）", "未完成"])
        try values(BuildParsingStatus.allCases, ["尚未取得编译结果", "受支持格式解析完成（日志边界完整）", "记录不完整 / 部分采集",
            "本次编译结果已整理", "仅展示已采集结果；检查范围不完整", "编译统计未完成"])
        try values(MembershipScope.allCases, ["未选择产品", "所选产品", "所选产品声明链接的组件",
            "所选产品声明复制的组件（目的地待验证）", "未声明链接/复制到所选产品（仍列入工程清点）", "本次扫描的 target"])
        try values([TargetBuildStatus.succeeded, .failed, .unavailable], ["succeeded", "failed", "unavailable"])
        var build = BuildDiagnostics()
        build.buildStatus = .succeeded
        build.isComplete = true
        try expect(build.statisticsComplete, "Build completeness uses the enum identity")
        try expect(build.formattedCount(4) == "4" && build.formattedCount(0) == "0",
            "Completed build counts remain numeric")
        build.buildStatus = .compilationFailed
        try expect(!build.statisticsComplete && build.buildStatus.isFailure, "Compilation failure cannot become a complete success")
        for count: Int? in [nil, 0, 4] {
            try expect(build.formattedCount(count) == L10n.text("build.statistics.not_completed"),
                "Incomplete builds hide partial, zero and unmeasured counts")
        }
        build.buildStatus = .succeeded
        build.isComplete = false
        try expect(build.formattedCount(4) == L10n.text("build.statistics.not_completed"), "Incomplete records hide counts even with a success marker")
        try expect(MembershipScope.selected.relevantToSelection && MembershipScope.linked.relevantToSelection
            && !MembershipScope.outside.relevantToSelection, "Component selection uses enum identity")
        do {
            _ = try decoder.decode(BuildStatus.self, from: Data("\"unexpected state\"".utf8))
            throw Failure.assertion("Unknown states must not silently become success or unmeasured")
        } catch is DecodingError { }
        if translated {
            try expect(BuildStatus.succeeded.title == "Succeeded" && BuildStatus.compilationFailed.title == "Compilation failed"
                && BuildParsingStatus.buildComplete.title == "Build results ready"
                && MembershipScope.linked.title == "Linked component", "Exercise actual translated UI values separately from wire values")
        }
        print("PASS typed states: schema v9 values / round trips / unknown rejection / build completeness / membership selection" + (translated ? " / English UI independence" : ""))
    }
}
