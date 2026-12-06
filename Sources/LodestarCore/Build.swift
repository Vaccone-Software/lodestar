public enum Build {
    public static let id: String = {
        #if DEBUG
            "\(Lodestar.version)-debug"
        #else
            Lodestar.version
        #endif
    }()
}
