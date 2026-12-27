import XCTest
@testable import DotistApp

final class SettingsSearchTests: XCTestCase {
    func testAllModulesAreRegisteredAndTargetsAreUnique() {
        let entries = SettingsSearchIndex.entries
        XCTAssertEqual(Set(entries.map(\.module)), Set(SettingsModule.allCases))
        XCTAssertEqual(Set(entries.map(\.id)).count, entries.count)
    }
    func testEveryModuleRemainsSearchableByItsTextLabel() {
        for module in SettingsModule.allCases {
            XCTAssertTrue(SettingsSearchIndex.matches(module.title).contains { $0.module == module }, module.title)
        }
    }
    func testEmptyWhitespaceAndUnknownQueryHaveNoResults() {
        for query in ["", "  \n\t", "no-such-setting-12345"] {
            XCTAssertTrue(SettingsSearchIndex.matches(query).isEmpty)
        }
    }
    func testTitlesMatchInSupportedLanguagesWithoutChangingInterfaceLanguage() {
        for query in ["开机启动", "Launch at login", "Ouvrir à la connexion"] {
            XCTAssertTrue(SettingsSearchIndex.matches(query).contains { $0.title == "开机启动" }, query)
        }
        for query in ["全部", "All", "Tout", "default color"] {
            XCTAssertTrue(SettingsSearchIndex.matches(query).contains { $0.target == "appearance.全部" && $0.title == "全部" }, query)
        }
        for query in ["强调色", "Accent color", "Couleur d’accentuation", "bamboo", "graphite"] {
            XCTAssertTrue(SettingsSearchIndex.matches(query).contains { $0.target == "appearance.强调色" && $0.title == "强调色" }, query)
        }
        for query in ["西文字体", "中文字体", "字体", "Google Fonts", "Latin font", "Police latine"] {
            XCTAssertTrue(SettingsSearchIndex.matches(query).contains { $0.module == .appearance }, query)
        }
        for query in ["分组便签背景透明度", "便签入场预览", "玻璃材质", "Glass material"] {
            XCTAssertFalse(SettingsSearchIndex.matches(query).contains { $0.module == .appearance }, query)
        }
    }
    func testTokensCanMatchAcrossModuleAndSettingTitle() {
        let matches = SettingsSearchIndex.matches("  GENERAL   LANGUAGE ")
        XCTAssertEqual(matches.map(\.title), ["语言"])
        XCTAssertTrue(SettingsSearchIndex.matches("General no-such-setting").isEmpty)
        XCTAssertTrue(SettingsSearchIndex.matches("ＭＣＰ").contains { $0.module == .mcp })
    }
    func testDuplicateTitlesNavigateToTheCorrectModule() {
        XCTAssertEqual(SettingsSearchIndex.matches("Menu bar 分组").map(\.target), ["menubar.分组"])
        XCTAssertEqual(SettingsSearchIndex.matches("General 分组").map(\.target), ["general.分组"])
    }
    func testDynamicGroupsReflectAddRenameAndDeleteWithoutCachedResults() {
        let work = SettingsSearchIndex.groupEntry(id: "work", name: "工作")
        let home = SettingsSearchIndex.groupEntry(id: "home", name: "家事")
        XCTAssertEqual(SettingsSearchIndex.matches("工作", in: [work, home]).map(\.target), ["appearance.color-work"])
        let renamed = SettingsSearchIndex.groupEntry(id: "work", name: "Projects")
        XCTAssertTrue(SettingsSearchIndex.matches("工作", in: [renamed, home]).isEmpty)
        XCTAssertEqual(SettingsSearchIndex.matches("group color Projects", in: [renamed, home]).map(\.id), [renamed.id])
        XCTAssertTrue(SettingsSearchIndex.matches("Projects", in: [home]).isEmpty)
    }
    func testToolbarColorAndVisibilityKeywordsAreDiscoverable() {
        for query in ["Toolbar Color", "工具栏 颜色", "Barre d'outils Couleur", "toolbar hidden"] {
            XCTAssertTrue(SettingsSearchIndex.matches(query).contains { $0.target == "toolbar.颜色" }, query)
        }
    }
    func testMenubarCountAndScopeKeywordsAreDiscoverable() {
        for query in ["待办数量", "菜单栏 数字", "Menu bar count"] {
            XCTAssertTrue(SettingsSearchIndex.matches(query).contains { $0.target == "menubar.显示内容" }, query)
        }
        for query in ["统计范围", "Menu bar Scope", "日期透视"] {
            XCTAssertTrue(SettingsSearchIndex.matches(query).contains { $0.target == "menubar.统计范围" }, query)
        }
    }
}
