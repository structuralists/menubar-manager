/// The autosave names of the app's own status items: its icon, and at each section boundary a divider with a second one
/// beside it (`pairSuffix`). `AXMenuBarInventory.ownWindowID` derives their window IDs from these names.
public enum OwnItemNames {
    public static let icon = "MenubarManagerIcon"
    public static let hiddenDivider = "MenubarManager.HiddenDivider"
    public static let alwaysHiddenDivider = "MenubarManager.AlwaysHiddenDivider"
    public static let pairSuffix = ".Pair"

    static let all = [hiddenDivider, hiddenDivider + pairSuffix, alwaysHiddenDivider, alwaysHiddenDivider + pairSuffix,
                      icon]
}
