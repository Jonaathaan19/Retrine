// The Show all page's rows and controller as 9.2.2 and 9.2.4 name them, built as module CreatorPages_ReleasesPageImpl
// (Redesigned/Artist/ArtistReleaseRow.swift, ArtistSections.x).
import UIKit

public enum ReleasesPageItem {
    public struct TitleRowItem { let id: String; let title: String }
    public struct ReleaseRowItem { let id: String; let uri: URL }
    public struct ReleaseRowWithAlbumV4Item { let id: String; let uri: URL }
    case titleRow(TitleRowItem)
    case releaseRow(ReleaseRowItem)
    case releaseRowWithAlbumV4(ReleaseRowWithAlbumV4Item)
}

struct ElementContentConfiguration<Props>: UIContentConfiguration {
    let id: String
    let props: Props
    func makeContentView() -> UIView & UIContentView { ElementContentView(self) }
    func updated(for state: UIConfigurationState) -> Self { self }
}

// As in release-rows-creator.swift: the cell's contentView, reused with each row's props, its ElementView inside.
final class ElementContentView<Props>: UIView, UIContentView {
    var elementConfiguration: ElementContentConfiguration<Props>
    var configuration: UIContentConfiguration {
        get { elementConfiguration }
        set { elementConfiguration = newValue as! ElementContentConfiguration<Props> }
    }
    init(_ configuration: ElementContentConfiguration<Props>) {
        elementConfiguration = configuration
        super.init(frame: .zero)
        let element = ElementView(frame: bounds)
        element.autoresizingMask = [.flexibleWidth, .flexibleHeight]
        addSubview(element)
    }
    func supports(_ configuration: UIContentConfiguration) -> Bool { configuration is ElementContentConfiguration<Props> }
    required init?(coder: NSCoder) { nil }
}

final class ElementView: UIView {}

func configure<Props>(_ cell: UICollectionViewCell, _ props: Props) -> UIView {
    cell.contentConfiguration = ElementContentConfiguration(id: UUID().uuidString, props: props)
    return cell.contentView
}

private struct Item { let configuration: ElementContentConfiguration<ReleasesPageItem> }
private struct Entry { let item: Item }
private struct Section { let items: [Int] }
private struct Snapshot { let sections: [Section]; let items: [Int: Entry] }
private struct Source { let contentSnapshot: Snapshot }
private struct Renderer { let contentDataSource: Source }
public class ReleasesViewController: UIViewController {
    fileprivate var collectionViewRenderer: Renderer?
}

@objc(SGRReleasesPageFixture)
public final class SGRReleasesPageFixture: NSObject {
    @objc(releaseRow:albumV4:in:)
    public static func releaseRow(_ album: String, albumV4: Bool, in cell: UICollectionViewCell) -> UIView {
        let uri = URL(string: album)!
        return configure(cell, albumV4 ? ReleasesPageItem.releaseRowWithAlbumV4(.init(id: album, uri: uri))
                                       : ReleasesPageItem.releaseRow(.init(id: album, uri: uri)))
    }

    @objc(titleRow:in:)
    public static func titleRow(_ title: String, in cell: UICollectionViewCell) -> UIView {
        configure(cell, ReleasesPageItem.titleRow(.init(id: title, title: title)))
    }

    @objc(controller)
    public static func controller() -> UIViewController { ReleasesViewController() }

    @objc(setAlbums:on:)
    public static func setAlbums(_ albums: [String], on controller: ReleasesViewController) {
        var items = [Int: Entry]()
        for (i, album) in albums.enumerated() {
            guard let url = URL(string: album) else { return }
            let props = ReleasesPageItem.releaseRow(.init(id: album, uri: url))
            items[i] = Entry(item: Item(configuration: ElementContentConfiguration(id: album, props: props)))
        }
        let snapshot = Snapshot(sections: [Section(items: Array(albums.indices))], items: items)
        controller.collectionViewRenderer = Renderer(contentDataSource: Source(contentSnapshot: snapshot))
    }
}
