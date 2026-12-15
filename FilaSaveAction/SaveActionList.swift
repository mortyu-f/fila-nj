import UIKit

final class SaveActionList: UITableViewController {
    struct Row {
        let title: String
        var detail: String? = nil
        var folder = false
        var open: (() -> Void)? = nil
    }

    struct Section {
        let title: String?
        let rows: [Row]
    }

    var sections: [Section] = [] {
        didSet { if isViewLoaded { tableView.reloadData() } }
    }
    var work: Task<Void, Never>?

    init(title: String) {
        super.init(style: .insetGrouped)
        self.title = title
        navigationItem.backButtonDisplayMode = .minimal
    }

    @available(*, unavailable)
    required init?(coder _: NSCoder) { fatalError("init(coder:) is not used") }

    deinit { work?.cancel() }

    override func numberOfSections(in _: UITableView) -> Int { sections.count }

    override func tableView(_: UITableView, numberOfRowsInSection section: Int) -> Int {
        sections[section].rows.count
    }

    override func tableView(_: UITableView, titleForHeaderInSection section: Int) -> String? {
        sections[section].title
    }

    override func tableView(_ tableView: UITableView, cellForRowAt indexPath: IndexPath) -> UITableViewCell {
        let row = sections[indexPath.section].rows[indexPath.row]
        let cell = tableView.dequeueReusableCell(withIdentifier: "folder")
            ?? UITableViewCell(style: .subtitle, reuseIdentifier: "folder")
        var content = UIListContentConfiguration.subtitleCell()
        content.text = row.title
        content.textProperties.numberOfLines = 0
        content.secondaryText = row.detail
        content.secondaryTextProperties.numberOfLines = 0
        content.image = row.folder ? UIImage(systemName: "folder") : nil
        cell.contentConfiguration = content
        cell.accessoryType = row.folder ? .disclosureIndicator : .none
        cell.selectionStyle = row.open == nil ? .none : .default
        cell.accessibilityTraits = row.open == nil ? .staticText : .button
        return cell
    }

    override func tableView(_ tableView: UITableView, didSelectRowAt indexPath: IndexPath) {
        tableView.deselectRow(at: indexPath, animated: true)
        sections[indexPath.section].rows[indexPath.row].open?()
    }
}
