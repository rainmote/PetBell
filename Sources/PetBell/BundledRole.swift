// Stable preference IDs and pack names shared by the wardrobe and the offline movie renderer.
enum BundledRole: String, CaseIterable {
    case gemini, orange, mint, jelly, luna, fish

    static let initial: BundledRole = .gemini

    var name: String {
        switch self {
        case .gemini: return "小紫"
        case .orange: return "橘子团"
        case .mint: return "薄荷啾"
        case .jelly: return "斧头仔"
        case .luna: return "月铃喵"
        case .fish: return "大肥鱼"
        }
    }
}
