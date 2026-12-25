public enum CountLabel {
    public static func windows(_ count: Int) -> String {
        count == 1 ? "1 window" : "\(count) windows"
    }

    public static func openTabs(_ count: Int) -> String {
        count == 1 ? "1 tab open" : "\(count) tabs open"
    }
}
