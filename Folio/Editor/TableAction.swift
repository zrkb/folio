import Foundation

/// What can be done to the table around the cell being edited.
enum TableAction: String, CaseIterable, Sendable {
    case insertRowAbove, insertRowBelow, insertColumnBefore, insertColumnAfter
    case moveRowUp, moveRowDown, moveColumnLeft, moveColumnRight
    case alignLeft, alignCenter, alignRight
    case sortAscending, sortDescending
    case deleteRow, deleteColumn, deleteTable

    static let menuGroups: [[TableAction]] = [
        [.insertRowAbove, .insertRowBelow, .insertColumnBefore, .insertColumnAfter],
        [.moveRowUp, .moveRowDown, .moveColumnLeft, .moveColumnRight],
        [.alignLeft, .alignCenter, .alignRight],
        [.sortAscending, .sortDescending],
        [.deleteRow, .deleteColumn, .deleteTable],
    ]

    var title: String {
        switch self {
        case .insertRowAbove: "Insert Row Above"
        case .insertRowBelow: "Insert Row Below"
        case .insertColumnBefore: "Insert Column Before"
        case .insertColumnAfter: "Insert Column After"
        case .moveRowUp: "Move Row Up"
        case .moveRowDown: "Move Row Down"
        case .moveColumnLeft: "Move Column Left"
        case .moveColumnRight: "Move Column Right"
        case .alignLeft: "Align Column Left"
        case .alignCenter: "Align Column Center"
        case .alignRight: "Align Column Right"
        case .sortAscending: "Sort Rows Ascending"
        case .sortDescending: "Sort Rows Descending"
        case .deleteRow: "Delete Row"
        case .deleteColumn: "Delete Column"
        case .deleteTable: "Delete Table"
        }
    }

    var systemImage: String {
        switch self {
        case .insertRowAbove: "rectangle.topthird.inset.filled"
        case .insertRowBelow: "rectangle.bottomthird.inset.filled"
        case .insertColumnBefore: "rectangle.leadingthird.inset.filled"
        case .insertColumnAfter: "rectangle.trailingthird.inset.filled"
        case .moveRowUp: "arrow.up"
        case .moveRowDown: "arrow.down"
        case .moveColumnLeft: "arrow.left"
        case .moveColumnRight: "arrow.right"
        case .alignLeft: "text.alignleft"
        case .alignCenter: "text.aligncenter"
        case .alignRight: "text.alignright"
        case .sortAscending: "arrow.up.arrow.down"
        case .sortDescending: "arrow.up.arrow.down"
        case .deleteRow: "minus.rectangle"
        case .deleteColumn: "minus.rectangle.portrait"
        case .deleteTable: "trash"
        }
    }
}
