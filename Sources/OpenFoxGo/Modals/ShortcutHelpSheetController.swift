import AppKit
import Foundation

/// Keyboard Shortcuts Cheat Sheet (`⌘/`) for OpenFoxGo.
@MainActor
final class ShortcutHelpSheetController: NSViewController {
    struct ShortcutItem {
        let keys: String
        let title: String
    }

    struct ShortcutSection {
        let title: String
        let items: [ShortcutItem]
    }

    static let sections: [ShortcutSection] = [
        ShortcutSection(title: "全局与房间导航", items: [
            ShortcutItem(keys: "⌘ 1", title: "切换至「棋室大厅」"),
            ShortcutItem(keys: "⌘ 2", title: "打开 / 切换至人机对弈房间"),
            ShortcutItem(keys: "⌘ 3", title: "打开 / 切换至自由摆棋房间"),
            ShortcutItem(keys: "⌘ 4", title: "打开 / 切换至棋谱复盘房间"),
            ShortcutItem(keys: "⌘ W", title: "关闭当前房间标签页"),
            ShortcutItem(keys: "⌘ K", title: "打开 AI 切磋 / 好友约战面板"),
            ShortcutItem(keys: "⌘ ,", title: "打开应用设置"),
            ShortcutItem(keys: "⌘ /", title: "显示本快捷键速查面板"),
        ]),
        ShortcutSection(title: "棋谱打谱、变化树与批注", items: [
            ShortcutItem(keys: "←  /  →", title: "上一手 / 下一手（支持分支内步进）"),
            ShortcutItem(keys: "⇧ ←  /  ⇧ →", title: "后退 10 手 / 前进 10 手"),
            ShortcutItem(keys: "Home  /  End", title: "跳回开局 / 跳至末手"),
            ShortcutItem(keys: "Space", title: "开始 / 暂停自动打谱"),
            ShortcutItem(keys: "Esc", title: "退出试下变化 / 返回主线 / 取消局部框选"),
            ShortcutItem(keys: "[  /  ]", title: "跳转至上一个 / 下一个恶手（Blunder）"),
        ]),
        ShortcutSection(title: "SGF 文件与视图切换", items: [
            ShortcutItem(keys: "⌘ O", title: "打开本地 SGF 棋谱"),
            ShortcutItem(keys: "⌘ S", title: "导出当前 SGF（含变化分支、批注与棋盘标记）"),
            ShortcutItem(keys: "⇧ ⌘ S", title: "导出含 KataGo AI 胜率与变化图评注 SGF"),
            ShortcutItem(keys: "⌘ R", title: "将当前对局 / 观战棋盘转入复盘房间"),
            ShortcutItem(keys: "⌘ N", title: "显示 / 隐藏棋盘手数"),
            ShortcutItem(keys: "⇧ ⌘ M", title: "静音 / 开启落子与读秒音效"),
            ShortcutItem(keys: "按住 ⌥ (Option)", title: "悬停 AI 选点时临时预览主变化图（PV）"),
        ]),
        ShortcutSection(title: "诊断与开发工具", items: [
            ShortcutItem(keys: "⌘ L", title: "账号管理 / 登录"),
            ShortcutItem(keys: "⌘ P", title: "打开 FGW 实时抓包监视器"),
            ShortcutItem(keys: "⌘ D", title: "打开网络诊断与通用 RPC 调试台"),
        ]),
    ]

    override func loadView() {
        view = NSView(frame: NSRect(x: 0, y: 0, width: 540, height: 520))
        setupUI()
    }

    private func setupUI() {
        let titleLbl = UIFactory.label("快捷键速查", size: 17, weight: .bold)
        let subtitleLbl = UIFactory.label("OpenFoxGo 常用键盘操作与复盘快捷方式", size: 11.5, color: StudioTheme.secondaryText)
        let closeBtn = UIFactory.button(title: "完成", prominent: true, controlSize: .small, target: self, action: #selector(closeSheet))
        let topRow = UIFactory.hStack(spacing: 8, alignment: .centerY, views: [
            UIFactory.vStack(spacing: 2, alignment: .leading, views: [titleLbl, subtitleLbl]),
            UIFactory.spacer(),
            closeBtn,
        ])

        let contentStack = UIFactory.vStack(spacing: 12, alignment: .leading)
        for section in Self.sections {
            let secTitle = UIFactory.label(section.title, size: 12, weight: .semibold, color: StudioTheme.indigo)
            let card = CardView()
            card.cornerRadius = 8
            let rowsStack = UIFactory.vStack(spacing: 6, alignment: .leading)
            for item in section.items {
                let keyBadge = PillBadge(text: item.keys, color: StudioTheme.amber)
                let descLbl = UIFactory.label(item.title, size: 12, color: StudioTheme.primaryText)
                let row = UIFactory.hStack(spacing: 10, alignment: .centerY, views: [keyBadge, descLbl, UIFactory.spacer()])
                rowsStack.addArrangedSubview(row)
                row.widthAnchor.constraint(equalTo: rowsStack.widthAnchor).isActive = true
            }
            card.addAutoLayoutSubview(rowsStack)
            rowsStack.pinEdges(to: card, insets: .init(top: 8, left: 10, bottom: 8, right: 10))
            contentStack.addArrangedSubview(secTitle)
            contentStack.addArrangedSubview(card)
            card.widthAnchor.constraint(equalTo: contentStack.widthAnchor).isActive = true
        }

        let scroll = NSScrollView()
        scroll.drawsBackground = false
        scroll.hasVerticalScroller = true
        scroll.autohidesScrollers = true
        let doc = ShortcutFlippedDocumentView()
        doc.translatesAutoresizingMaskIntoConstraints = false
        doc.addAutoLayoutSubview(contentStack)
        contentStack.pinEdges(to: doc, insets: .init(top: 2, left: 0, bottom: 6, right: 6))
        scroll.documentView = doc
        doc.widthAnchor.constraint(equalTo: scroll.contentView.widthAnchor).isActive = true

        let mainStack = UIFactory.vStack(spacing: 12, alignment: .leading, views: [topRow, scroll])
        topRow.widthAnchor.constraint(equalTo: mainStack.widthAnchor).isActive = true
        scroll.widthAnchor.constraint(equalTo: mainStack.widthAnchor).isActive = true

        view.addAutoLayoutSubview(mainStack)
        mainStack.pinEdges(to: view, insets: .init(top: 16, left: 18, bottom: 16, right: 18))
    }

    @objc private func closeSheet() {
        dismiss(nil)
    }
}

private final class ShortcutFlippedDocumentView: NSView {
    override var isFlipped: Bool { true }
}
