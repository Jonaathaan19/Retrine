// The album a row of an artist's release lists is, from the props Element_List's cell renders: the 9.2.2 and 9.2.4
// binaries' reflection metadata name, for the artist page's list, CreatorPages_CreatorPageImpl.LCR_Structure with
// .albumRelease / .albumDownloadedRelease, each an item whose albumUri is a URL; for its Show all page,
// CreatorPages_ReleasesPageImpl.ReleasesPageItem with .releaseRow / .releaseRowWithAlbumV4, each an item whose uri is
// a URL. The cell's contentView itself is an Element_UIKit.ElementContentView holding them as elementConfiguration.props.
// Any other model, case or shape -- 9.1.90 has none of these types -- is no release. Main thread only.
import UIKit

@objc(SGRArtistReleaseRow)
final class SGRArtistReleaseRow: NSObject {
    private static let releaseFields = [
        "CreatorPages_CreatorPageImpl.LCR_Structure": ["albumRelease": "albumUri", "albumDownloadedRelease": "albumUri"],
        "CreatorPages_ReleasesPageImpl.ReleasesPageItem": ["releaseRow": "uri", "releaseRowWithAlbumV4": "uri"],
    ]

    @objc(rowOf:)
    static func row(of content: UIView) -> Any? {
        guard let configuration = SGStoredField.child(content, "elementConfiguration") else { return nil }
        return row(configuration)
    }

    private static func row(_ configuration: Any) -> Any? {
        guard let props = SGStoredField.child(configuration, "props") else { return nil }
        let model = String(reflecting: type(of: props))
        guard let fields = releaseFields[model] else { return nil }
        let structure = Mirror(reflecting: props)
        guard structure.displayStyle == .enum, let item = structure.children.first, let label = item.label else { return nil }
        if model == "CreatorPages_ReleasesPageImpl.ReleasesPageItem", label == "titleRow" { return NSNull() }
        guard let field = fields[label], let url = SGStoredField.child(item.value, field) as? URL else { return nil }
        return url.absoluteString
    }

    // Element_List retains the same props for rows it has not displayed. NSNull identifies Show all's headings.
    @objc(rowsIn:controller:)
    static func rows(in list: UICollectionView, controller: UIViewController?) -> [IndexPath: Any]? {
        func field(_ value: Any, _ key: String) -> Any? {
            guard let stored = SGStoredField.child(value, key) else { return nil }
            let mirror = Mirror(reflecting: stored)
            return mirror.displayStyle == .optional ? mirror.children.first?.value : stored
        }
        guard let owner = controller ?? list.superview as UIResponder?,
              let renderer = field(owner, controller == nil ? "renderer" : "collectionViewRenderer"),
              let data = field(renderer, "contentDataSource"),
              let snapshot = field(data, "contentSnapshot"),
              let items = field(snapshot, "items") as? [AnyHashable: Any],
              let sections = field(snapshot, "sections") as? [Any],
              sections.count == list.numberOfSections else { return nil }
        var result: [IndexPath: Any] = [:]
        for (section, group) in sections.enumerated() {
            guard let ids = field(group, "items") as? [AnyHashable],
                  ids.count == list.numberOfItems(inSection: section) else { return nil }
            for (index, key) in ids.enumerated() {
                guard let entry = items[key], let item = SGStoredField.child(entry, "item"),
                      let configuration = SGStoredField.child(item, "configuration") else { return nil }
                result[IndexPath(item: index, section: section)] = row(configuration)
            }
        }
        return result
    }
}
