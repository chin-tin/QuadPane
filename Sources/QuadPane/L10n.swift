import Foundation

/// In-app localization. English strings in the code are the keys; other languages are looked up
/// in a table, so the language can be switched from Settings without restarting.
/// To add a language: add a case to `Language` and a table to `tables`.
enum L10n {
    enum Language: String, CaseIterable {
        case english = "en"
        case traditionalChinese = "zh-Hant"

        /// Shown in the language picker, always in the language's own name.
        var displayName: String {
            switch self {
            case .english: return "English"
            case .traditionalChinese: return "繁體中文"
            }
        }
    }

    private static let defaultsKey = "language"

    static var current: Language = {
        let saved = UserDefaults.standard.string(forKey: defaultsKey) ?? ""
        return Language(rawValue: saved) ?? .english
    }()

    static func setLanguage(_ language: Language) {
        current = language
        UserDefaults.standard.set(language.rawValue, forKey: defaultsKey)
    }

    static func translate(_ english: String) -> String {
        if current == .english { return english }
        return tables[current]?[english] ?? english
    }

    private static let tables: [Language: [String: String]] = [
        .traditionalChinese: traditionalChinese,
    ]

    private static let traditionalChinese: [String: String] = [
        // App menu and settings
        "About QuadPane": "關於 QuadPane",
        "Settings…": "設定…",
        "Settings": "設定",
        "Settings (⌘,)": "設定（⌘,）",
        "Language": "語言",
        "Changes apply immediately.": "變更會立即生效。",
        "macOS asks separately for each protected folder. To stop the prompts, turn on Full Disk Access for QuadPane, then reopen the app.":
            "macOS 會針對每個受保護的檔案夾分別詢問。若要一次解決，請替 QuadPane 開啟「完全取用磁碟」，然後重新打開 app。",
        "Open Full Disk Access Settings…": "打開「完全取用磁碟」設定…",
        "Hide QuadPane": "隱藏 QuadPane",
        "Quit QuadPane": "結束 QuadPane",

        // File menu and context menu
        "File": "檔案",
        "New Folder…": "新增檔案夾…",
        "New Folder": "新增檔案夾",
        "untitled folder": "未命名檔案夾",
        "Open": "打開",
        "Quick Look": "快速查看",
        "Rename…": "重新命名…",
        "Rename": "重新命名",
        "Show in Finder": "在 Finder 顯示",
        "Copy Path": "拷貝路徑",
        "Move to Trash": "丟到垃圾桶",

        // Edit menu
        "Edit": "編輯",
        "Undo": "還原",
        "Undo %@": "還原「%@」",
        "Cut": "剪下",
        "Copy": "拷貝",
        "Paste": "貼上",
        "Select All": "全選",
        "Move": "搬移",

        // View menu
        "View": "顯示方式",
        "Layout": "版面",
        "Single Pane": "單一窗格",
        "Two Columns": "左右兩欄",
        "Two Rows": "上下兩列",
        "Three Columns": "三欄",
        "Three Rows": "三列",
        "One Left, Two Right": "左一右二",
        "Two Left, One Right": "左二右一",
        "One Top, Two Bottom": "上一下二",
        "Two Top, One Bottom": "上二下一",
        "Four Panes (Grid)": "四格（田字）",
        "Four Columns": "四欄",
        "Equalize Panes": "窗格等分",
        "Reset Sizes to Defaults": "還原預設尺寸",
        "Restores column widths, sort order, sidebar width and pane sizes": "還原欄位寬度、排序方式、側邊欄寬度與窗格大小",
        "Link: Independent": "連動：各自獨立",
        "Link: Paired (Left Drives Right)": "連動：成對（1 帶 2、3 帶 4）",
        "Link: Chained (Each Drives Next)": "連動：串連（每格帶下一格）",
        "Cycle Link Mode": "切換連動模式",
        "Independent": "各自獨立",
        "Paired": "成對連動",
        "Chained": "串連",
        "Off": "關",
        "Pair": "成對",
        "Chain": "串連",
        "Show Hidden Files": "顯示隱藏檔",
        "Show hidden files": "顯示隱藏檔",
        "Show hidden files (⇧⌘.)": "顯示隱藏檔（⇧⌘.）",
        "Hidden": "隱藏檔",
        "Filter": "篩選",
        "Refresh": "重新整理",

        // Go menu
        "Go": "前往",
        "Back": "返回",
        "Enclosing Folder": "上層檔案夾",
        "Enclosing folder": "上層檔案夾",
        "Home": "個人專屬",
        "Desktop": "桌面",
        "Documents": "文件",
        "Downloads": "下載項目",
        "Applications": "應用程式",

        // Favorites
        "Favorites": "最愛",
        "Add Current Folder to Favorites": "將目前檔案夾加入最愛",
        "Remove Current Folder from Favorites": "從最愛移除目前檔案夾",

        // Window menu
        "Window": "視窗",
        "Minimize": "縮到最小",
        "Zoom": "縮放",

        // Toolbar tooltips
        "Independent: panes do not affect each other": "各自獨立：每一格互不影響",
        "Paired: double-click a folder in pane 1 to open it in pane 2 (and 3 in 4)":
            "成對連動：在第 1 格雙擊檔案夾，會在第 2 格打開（第 3 格帶第 4 格）",
        "Chained: double-click a folder in any pane to open it in the next pane":
            "串連：在任一格雙擊檔案夾，會在下一格打開",
        "Undo the last file operation (⌘Z)": "還原上一個檔案操作（⌘Z）",

        // Activity, cut and paste, sizes, volumes
        "Moving…": "正在搬移…",
        "Copying…": "正在拷貝…",
        "Moving %ld of %ld…": "正在搬移第 %ld 個，共 %ld 個…",
        "Copying %ld of %ld…": "正在拷貝第 %ld 個，共 %ld 個…",
        "Stop": "停止",
        "Stop after the item currently being processed": "處理完目前這個項目後停止",
        "Stopped. The remaining items were left where they were.": "已停止，其餘項目留在原處。",
        "A name cannot contain “/”.": "名稱不能包含「/」。",
        "Calculate Folder Sizes": "計算檔案夾大小",
        "Calculate folder sizes (slower in large folders)": "計算檔案夾大小（大型檔案夾會比較慢）",
        "Volumes": "磁碟",
        "Eject “%@”": "退出「%@」",

        // Redo, Open With, info, archives, search, new file
        "Redo": "重做",
        "Redo %@": "重做「%@」",
        "Open With": "打開檔案的應用程式",
        "No file selected": "沒有選取檔案",
        " (default)": "（預設）",
        "Other…": "其他…",
        "Get Info": "取得資訊",
        "Calculating size…": "正在計算大小…",
        "%@ (%@ bytes)": "%@（%@ 位元組）",
        "Where": "位置",
        "Created": "製作日期",
        "Modified": "修改日期",
        "Permissions": "權限",
        "Owner": "擁有者",
        "Compress": "壓縮",
        "Extract": "解壓縮",
        "Extract Here": "解壓縮到這裡",
        "Archive": "封存檔",
        "Compressing…": "正在壓縮…",
        "Extracting…": "正在解壓縮…",
        "New File…": "新增檔案…",
        "New File": "新增檔案",
        "untitled.txt": "未命名.txt",
        "Could not create “%@”.": "無法建立「%@」。",
        "Go to Folder…": "前往檔案夾…",
        "Go to Folder": "前往檔案夾",
        "Searching subfolders…": "正在搜尋子檔案夾…",
        "%ld found in subfolders (Esc to go back)": "在子檔案夾中找到 %ld 個（按 Esc 返回）",
        "First %ld matches in subfolders (Esc to go back)": "子檔案夾中的前 %ld 個結果（按 Esc 返回）",
        "an item with this name already exists at the destination; skipped": "目的地已有同名項目，已略過",

        // Sidebar
        "Show Sidebar": "顯示側邊欄",
        "Sidebar": "側邊欄",
        "Show or hide the sidebar (⌥⌘S)": "顯示或隱藏側邊欄（⌥⌘S）",
        "Remove from Favorites": "從最愛移除",
        "Add to Favorites": "加入最愛",

        // Pane badges
        "Pane %ld: independent": "第 %ld 格：各自獨立",
        "Pane %ld: double-click a folder here to open it in pane %ld": "第 %ld 格：在這裡雙擊檔案夾，會在第 %ld 格打開",
        "Pane %ld: follows pane %ld": "第 %ld 格：跟隨第 %ld 格",
        "Pane %ld: follows pane %ld and drives pane %ld": "第 %ld 格：跟隨第 %ld 格，並帶動第 %ld 格",

        // Pane list
        "Name": "名稱",
        "Size": "大小",
        "Kind": "種類",
        "Date Modified": "修改日期",
        "1 item": "1 個項目",
        "%ld items": "%ld 個項目",
        "%ld of %ld selected": "已選 %ld 個，共 %ld 個",
        "%ld of %ld shown": "顯示 %ld 個，共 %ld 個",
        "Cannot read folder: %@": "無法讀取檔案夾：%@",
        "“%@” already exists": "「%@」已經存在",

        // Alerts
        "OK": "好",
        "Cancel": "取消",
        "Some items could not be completed": "有些項目沒有完成",
        "…and %ld more": "…以及另外 %ld 個",
        "Cannot put “%@” inside itself": "無法把「%@」放進它自己裡面",
        "an item with this name already exists at the original location; not moved back":
            "原位置已有同名項目，未搬回",
    ]
}

/// Translates a UI string into the current language.
func tr(_ english: String) -> String {
    return L10n.translate(english)
}

/// Translates a format string, then fills in its arguments (`%@` for text, `%ld` for integers).
func trf(_ english: String, _ arguments: CVarArg...) -> String {
    return String(format: L10n.translate(english), arguments: arguments)
}
