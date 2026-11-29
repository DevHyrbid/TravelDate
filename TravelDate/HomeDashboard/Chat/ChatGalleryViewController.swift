//
//  ChatGalleryViewController.swift
//  TravelDate
//
//  UIKit only. All loading / grouping / upload logic lives in ChatGalleryPresenter.
//  This file builds the UI and forwards user actions to the presenter.
//
//  Usage (e.g. from ChatMessageVc's header):
//      let vc = ChatGalleryViewController(roomId: roomId, roomTitle: roomTitle)
//      navigationController?.pushViewController(vc, animated: true)
//
//  NOTE: Saving to Photos requires `NSPhotoLibraryAddUsageDescription` in Info.plist,
//  e.g. "Save trip memories to your photo library."
//

import UIKit
import Photos
import PhotosUI
import UniformTypeIdentifiers
import Kingfisher
import AVKit
import AVFoundation

// MARK: - Theme

private enum GalleryTheme {
    static let background = UIColor(hex: "#0B0D0D")
    static let surface    = UIColor(hex: "#161A1D")
    static let accent     = UIColor(hex: "#FF7A00")
    static let secondaryText = UIColor.white.withAlphaComponent(0.6)
    static let gridSpacing: CGFloat = 3
    static let columns = 3
}

// MARK: - Gallery View Controller

@MainActor
final class ChatGalleryViewController: UIViewController {

    // MARK: - Presenter

    private lazy var presenter = ChatGalleryPresenter(roomId: roomId, view: self, canDeleteAll: canDeleteAll)
    private let roomId: String
    private let roomTitle: String
    private let canDeleteAll: Bool
    private var isSelecting = false
    private var isSaving = false

    // MARK: - UI

    private let backButton = UIButton(type: .system)
    private let selectButton = UIButton(type: .system)
    private let selectAllButton = UIButton(type: .system)
    private let deleteButton = UIButton(type: .system)
    private let downloadButton = UIButton(type: .system)
    private let selectionBar = UIStackView()
    private let titleLabel = UILabel()
    private let summaryLabel = UILabel()
    private let filterBar = FilterPillBar(filters: GalleryFilter.allCases)

    private lazy var collectionView = UICollectionView(frame: .zero, collectionViewLayout: makeLayout())
    private let refreshControl = UIRefreshControl()
    private let loadingIndicator = UIActivityIndicatorView(style: .large)
    private let emptyView = GalleryEmptyView()
    private let addButton = UIButton(type: .system)

    private typealias DataSource = UICollectionViewDiffableDataSource<String, String>
    private var dataSource: DataSource!

    // MARK: - Init

    /// `canDeleteAll`: pass true when the current user is the group creator/admin.
    init(roomId: String, roomTitle: String, canDeleteAll: Bool = false) {
        self.roomId = roomId
        self.roomTitle = roomTitle
        self.canDeleteAll = canDeleteAll
        super.init(nibName: nil, bundle: nil)
        hidesBottomBarWhenPushed = true
    }

    required init?(coder: NSCoder) { fatalError("init(coder:) not used") }

    // MARK: - Lifecycle

    override func viewDidLoad() {
        super.viewDidLoad()
        setupUI()
        configureDataSource()
        presenter.load()
    }

    override func viewWillAppear(_ animated: Bool) {
        super.viewWillAppear(animated)
        navigationController?.setNavigationBarHidden(true, animated: animated)
    }

    override var preferredStatusBarStyle: UIStatusBarStyle { .lightContent }
}

// MARK: - Setup

private extension ChatGalleryViewController {

    func setupUI() {
        view.backgroundColor = GalleryTheme.background

        // Header
        backButton.setImage(UIImage(systemName: "chevron.left"), for: .normal)
        backButton.tintColor = .white
        backButton.backgroundColor = UIColor.white.withAlphaComponent(0.1)
        backButton.layer.cornerRadius = 18
        backButton.accessibilityLabel = "Back"
        backButton.addTarget(self, action: #selector(backTapped), for: .touchUpInside)

        selectButton.setTitle("Select", for: .normal)
        selectButton.titleLabel?.font = .systemFont(ofSize: 15, weight: .semibold)
        selectButton.tintColor = .white
        selectButton.backgroundColor = UIColor.white.withAlphaComponent(0.1)
        selectButton.layer.cornerRadius = 18
        selectButton.contentEdgeInsets = UIEdgeInsets(top: 0, left: 14, bottom: 0, right: 14)
        selectButton.isHidden = true
        selectButton.addTarget(self, action: #selector(selectTapped), for: .touchUpInside)

        selectAllButton.setTitle("Select All", for: .normal)
        selectAllButton.titleLabel?.font = .systemFont(ofSize: 15, weight: .semibold)
        selectAllButton.tintColor = .white
        selectAllButton.backgroundColor = UIColor.white.withAlphaComponent(0.1)
        selectAllButton.layer.cornerRadius = 18
        selectAllButton.contentEdgeInsets = UIEdgeInsets(top: 0, left: 14, bottom: 0, right: 14)
        selectAllButton.isHidden = true
        selectAllButton.addTarget(self, action: #selector(selectAllTapped), for: .touchUpInside)

        // Selection bar: [Save] [Delete] — compact pills
        let pillFont = UIFont.systemFont(ofSize: 15, weight: .semibold)
        let pillSymbol = UIImage.SymbolConfiguration(pointSize: 13, weight: .semibold)
        let pillInsets = NSDirectionalEdgeInsets(top: 10, leading: 16, bottom: 10, trailing: 16)
        let fontTransformer = UIConfigurationTextAttributesTransformer { attributes in
            var attributes = attributes
            attributes.font = pillFont
            return attributes
        }

        var downloadConfig = UIButton.Configuration.filled()
        downloadConfig.title = "Save"
        downloadConfig.image = UIImage(systemName: "arrow.down.to.line", withConfiguration: pillSymbol)
        downloadConfig.imagePadding = 6
        downloadConfig.baseBackgroundColor = .white
        downloadConfig.baseForegroundColor = .black
        downloadConfig.cornerStyle = .capsule
        downloadConfig.contentInsets = pillInsets
        downloadConfig.titleTextAttributesTransformer = fontTransformer
        downloadConfig.titleLineBreakMode = .byTruncatingTail
        downloadButton.configuration = downloadConfig
        downloadButton.accessibilityLabel = "Save selected to Photos"
        downloadButton.addTarget(self, action: #selector(downloadSelectedTapped), for: .touchUpInside)

        var deleteConfig = UIButton.Configuration.filled()
        deleteConfig.title = "Delete"
        deleteConfig.image = UIImage(systemName: "trash", withConfiguration: pillSymbol)
        deleteConfig.imagePadding = 6
        deleteConfig.baseBackgroundColor = .systemRed
        deleteConfig.baseForegroundColor = .white
        deleteConfig.cornerStyle = .capsule
        deleteConfig.contentInsets = pillInsets
        deleteConfig.titleTextAttributesTransformer = fontTransformer
        deleteConfig.titleLineBreakMode = .byTruncatingTail
        deleteButton.configuration = deleteConfig
        deleteButton.addTarget(self, action: #selector(deleteSelectedTapped), for: .touchUpInside)

        selectionBar.axis = .horizontal
        selectionBar.spacing = 10
        selectionBar.addArrangedSubview(downloadButton)
        selectionBar.addArrangedSubview(deleteButton)
        selectionBar.alpha = 0
        selectionBar.isHidden = true

        titleLabel.text = "Memories"
        titleLabel.font = .systemFont(ofSize: 28, weight: .bold)
        titleLabel.textColor = .white

        summaryLabel.text = roomTitle
        summaryLabel.font = .systemFont(ofSize: 14, weight: .medium)
        summaryLabel.textColor = GalleryTheme.secondaryText

        filterBar.onSelect = { [weak self] filter in
            UISelectionFeedbackGenerator().selectionChanged()
            self?.presenter.setFilter(filter)
        }

        // Grid
        collectionView.backgroundColor = .clear
        collectionView.delegate = self
        collectionView.alwaysBounceVertical = true
        collectionView.contentInset.bottom = 100     // room for the add button
        collectionView.register(GalleryCell.self, forCellWithReuseIdentifier: GalleryCell.reuseId)
        collectionView.register(GallerySectionHeader.self,
                                forSupplementaryViewOfKind: UICollectionView.elementKindSectionHeader,
                                withReuseIdentifier: GallerySectionHeader.reuseId)
        refreshControl.tintColor = .white
        refreshControl.addTarget(self, action: #selector(pulledToRefresh), for: .valueChanged)
        collectionView.refreshControl = refreshControl

        loadingIndicator.color = .white
        loadingIndicator.hidesWhenStopped = true

        emptyView.isHidden = true
        emptyView.onAdd = { [weak self] in self?.addTapped() }

        // Floating add button
        var config = UIButton.Configuration.filled()
        config.image = UIImage(systemName: "plus",
                               withConfiguration: UIImage.SymbolConfiguration(pointSize: 20, weight: .bold))
        config.baseBackgroundColor = GalleryTheme.accent
        config.baseForegroundColor = .white
        config.cornerStyle = .capsule
        addButton.configuration = config
        addButton.accessibilityLabel = "Add photos or videos"
        addButton.layer.shadowColor = GalleryTheme.accent.cgColor
        addButton.layer.shadowOpacity = 0.45
        addButton.layer.shadowRadius = 14
        addButton.layer.shadowOffset = CGSize(width: 0, height: 6)
        addButton.addTarget(self, action: #selector(addTapped), for: .touchUpInside)

        let titleStack = UIStackView(arrangedSubviews: [titleLabel, summaryLabel])
        titleStack.axis = .vertical
        titleStack.spacing = 2

        [backButton, selectButton, selectAllButton, titleStack, filterBar, collectionView, loadingIndicator, emptyView, addButton, selectionBar].forEach {
            $0.translatesAutoresizingMaskIntoConstraints = false
            view.addSubview($0)
        }

        let guide = view.safeAreaLayoutGuide
        NSLayoutConstraint.activate([
            backButton.topAnchor.constraint(equalTo: guide.topAnchor, constant: 8),
            backButton.leadingAnchor.constraint(equalTo: view.leadingAnchor, constant: 16),
            backButton.widthAnchor.constraint(equalToConstant: 36),
            backButton.heightAnchor.constraint(equalToConstant: 36),

            selectButton.centerYAnchor.constraint(equalTo: backButton.centerYAnchor),
            selectButton.trailingAnchor.constraint(equalTo: view.trailingAnchor, constant: -16),
            selectButton.heightAnchor.constraint(equalToConstant: 36),

            selectAllButton.centerYAnchor.constraint(equalTo: backButton.centerYAnchor),
            selectAllButton.trailingAnchor.constraint(equalTo: selectButton.leadingAnchor, constant: -8),
            selectAllButton.heightAnchor.constraint(equalToConstant: 36),

            selectionBar.centerXAnchor.constraint(equalTo: view.centerXAnchor),
            selectionBar.bottomAnchor.constraint(equalTo: guide.bottomAnchor, constant: -16),
            selectionBar.leadingAnchor.constraint(greaterThanOrEqualTo: view.leadingAnchor, constant: 20),

            titleStack.topAnchor.constraint(equalTo: backButton.bottomAnchor, constant: 14),
            titleStack.leadingAnchor.constraint(equalTo: view.leadingAnchor, constant: 20),
            titleStack.trailingAnchor.constraint(equalTo: view.trailingAnchor, constant: -20),

            filterBar.topAnchor.constraint(equalTo: titleStack.bottomAnchor, constant: 16),
            filterBar.leadingAnchor.constraint(equalTo: view.leadingAnchor, constant: 20),
            filterBar.trailingAnchor.constraint(lessThanOrEqualTo: view.trailingAnchor, constant: -20),
            filterBar.heightAnchor.constraint(equalToConstant: 36),

            collectionView.topAnchor.constraint(equalTo: filterBar.bottomAnchor, constant: 12),
            collectionView.leadingAnchor.constraint(equalTo: view.leadingAnchor),
            collectionView.trailingAnchor.constraint(equalTo: view.trailingAnchor),
            collectionView.bottomAnchor.constraint(equalTo: view.bottomAnchor),

            loadingIndicator.centerXAnchor.constraint(equalTo: collectionView.centerXAnchor),
            loadingIndicator.centerYAnchor.constraint(equalTo: collectionView.centerYAnchor),

            emptyView.centerYAnchor.constraint(equalTo: collectionView.centerYAnchor, constant: -30),
            emptyView.leadingAnchor.constraint(equalTo: view.leadingAnchor, constant: 32),
            emptyView.trailingAnchor.constraint(equalTo: view.trailingAnchor, constant: -32),

            addButton.trailingAnchor.constraint(equalTo: view.trailingAnchor, constant: -20),
            addButton.bottomAnchor.constraint(equalTo: guide.bottomAnchor, constant: -16),
            addButton.widthAnchor.constraint(equalToConstant: 58),
            addButton.heightAnchor.constraint(equalToConstant: 58),
        ])
    }

    /// 3-column square grid, grouped by month with a header per section.
    func makeLayout() -> UICollectionViewLayout {
        let spacing = GalleryTheme.gridSpacing
        let fraction = 1.0 / CGFloat(GalleryTheme.columns)

        let item = NSCollectionLayoutItem(layoutSize: .init(
            widthDimension: .fractionalWidth(fraction),
            heightDimension: .fractionalWidth(fraction)))
        item.contentInsets = .init(top: spacing / 2, leading: spacing / 2,
                                   bottom: spacing / 2, trailing: spacing / 2)

        let group = NSCollectionLayoutGroup.horizontal(
            layoutSize: .init(widthDimension: .fractionalWidth(1),
                              heightDimension: .fractionalWidth(fraction)),
            subitems: [item])

        let section = NSCollectionLayoutSection(group: group)
        section.contentInsets = .init(top: 0, leading: 12, bottom: 18, trailing: 12)

        let header = NSCollectionLayoutBoundarySupplementaryItem(
            layoutSize: .init(widthDimension: .fractionalWidth(1), heightDimension: .absolute(40)),
            elementKind: UICollectionView.elementKindSectionHeader,
            alignment: .top)
        section.boundarySupplementaryItems = [header]

        return UICollectionViewCompositionalLayout(section: section)
    }

    func configureDataSource() {
        dataSource = DataSource(collectionView: collectionView) { [weak self] collectionView, indexPath, id in
            let cell = collectionView.dequeueReusableCell(withReuseIdentifier: GalleryCell.reuseId,
                                                          for: indexPath) as? GalleryCell
            if let item = self?.presenter.item(id: id) {
                cell?.configure(with: item)
            }
            return cell ?? UICollectionViewCell()
        }

        dataSource.supplementaryViewProvider = { [weak self] collectionView, kind, indexPath in
            let header = collectionView.dequeueReusableSupplementaryView(
                ofKind: kind, withReuseIdentifier: GallerySectionHeader.reuseId, for: indexPath) as? GallerySectionHeader
            if let section = self?.presenter.sections[safe: indexPath.section] {
                header?.configure(title: section.title, count: section.items.count)
            }
            return header
        }
    }
}

// MARK: - Actions

private extension ChatGalleryViewController {

    @objc func backTapped() {
        if let nav = navigationController, nav.viewControllers.first !== self {
            nav.popViewController(animated: true)
        } else {
            dismiss(animated: true)
        }
    }

    @objc func pulledToRefresh() {
        presenter.refresh()
    }

    @objc func addTapped() {
        UIImpactFeedbackGenerator(style: .light).impactOccurred()

        // No camera (e.g. Simulator) → go straight to the library.
        guard UIImagePickerController.isSourceTypeAvailable(.camera) else {
            presentLibraryPicker()
            return
        }

        let sheet = UIAlertController(title: "Add memories", message: nil, preferredStyle: .actionSheet)
        let camera = UIAlertAction(title: "Take Photo or Video", style: .default) { [weak self] _ in
            self?.presentCameraIfAllowed()
        }
        camera.setValue(UIImage(systemName: "camera"), forKey: "image")
        let library = UIAlertAction(title: "Choose from Library", style: .default) { [weak self] _ in
            self?.presentLibraryPicker()
        }
        library.setValue(UIImage(systemName: "photo.on.rectangle"), forKey: "image")
        sheet.addAction(camera)
        sheet.addAction(library)
        sheet.addAction(UIAlertAction(title: "Cancel", style: .cancel))
        if let popover = sheet.popoverPresentationController {
            let anchor: UIView = addButton.alpha > 0 ? addButton : view
            popover.sourceView = anchor
            popover.sourceRect = anchor === view
                ? CGRect(x: view.bounds.midX, y: view.bounds.midY, width: 0, height: 0)
                : anchor.bounds
        }
        sheet.view.tintColor = GalleryTheme.accent
        present(sheet, animated: true)
    }

    // MARK: Camera

    func presentCameraIfAllowed() {
        switch AVCaptureDevice.authorizationStatus(for: .video) {
        case .authorized:
            presentCamera()
        case .notDetermined:
            AVCaptureDevice.requestAccess(for: .video) { granted in
                DispatchQueue.main.async { [weak self] in
                    granted ? self?.presentCamera() : self?.showCameraAccessDenied()
                }
            }
        default:
            showCameraAccessDenied()
        }
    }

    func presentCamera() {
        let picker = UIImagePickerController()
        picker.sourceType = .camera
        picker.mediaTypes = [UTType.image.identifier, UTType.movie.identifier]
        picker.cameraCaptureMode = .photo
        picker.videoQuality = .typeHigh
        picker.delegate = self
        picker.modalPresentationStyle = .fullScreen
        present(picker, animated: true)
    }

    func showCameraAccessDenied() {
        let alert = UIAlertController(
            title: "Allow camera access",
            message: "To capture memories, allow TravelDate to use the camera in Settings.",
            preferredStyle: .alert)
        alert.addAction(UIAlertAction(title: "Not Now", style: .cancel))
        alert.addAction(UIAlertAction(title: "Open Settings", style: .default) { _ in
            if let url = URL(string: UIApplication.openSettingsURLString) {
                UIApplication.shared.open(url)
            }
        })
        present(alert, animated: true)
    }

    // MARK: Library

    func presentLibraryPicker() {
        // PHPicker needs no photo-library permission prompt.
        var config = PHPickerConfiguration()
        config.filter = .any(of: [.images, .videos])
        config.selectionLimit = ChatGalleryPresenter.maxSelection
        config.preferredAssetRepresentationMode = .compatible   // H.264 / JPEG — plays everywhere
        let picker = PHPickerViewController(configuration: config)
        picker.delegate = self
        present(picker, animated: true)
    }

    // MARK: Select mode

    @objc func selectTapped() {
        setSelecting(!isSelecting)
    }

    func setSelecting(_ on: Bool) {
        isSelecting = on
        collectionView.allowsMultipleSelection = on
        if !on {
            collectionView.indexPathsForSelectedItems?.forEach {
                collectionView.deselectItem(at: $0, animated: false)
            }
        }
        selectButton.setTitle(on ? "Cancel" : "Select", for: .normal)
        selectAllButton.isHidden = !on
        selectionBar.isHidden = false
        UIView.animate(withDuration: 0.2) {
            self.addButton.alpha = on ? 0 : 1
            self.selectionBar.alpha = on ? 1 : 0
        } completion: { _ in
            self.selectionBar.isHidden = !self.isSelecting
        }
        updateSelectionButtons()
    }

    /// Selected items in grid order.
    func selectedItems() -> [GalleryItem] {
        (collectionView.indexPathsForSelectedItems ?? [])
            .sorted()
            .compactMap { dataSource.itemIdentifier(for: $0) }
            .compactMap { presenter.item(id: $0) }
    }

    func updateSelectionButtons() {
        let selected = selectedItems()
        let savable = selected.filter { $0.state == .uploaded }.count
        let deletable = selected.filter { presenter.canDelete($0) }.count

        if !isSaving {
            downloadButton.configuration?.title = savable > 0 ? "Save (\(savable))" : "Save"
        }
        downloadButton.isEnabled = savable > 0 && !isSaving

        deleteButton.configuration?.title = deletable > 0 ? "Delete (\(deletable))" : "Delete"
        deleteButton.isEnabled = deletable > 0 && !isSaving

        let selectable = selectableIndexPaths()
        let allSelected = !selectable.isEmpty
            && Set(collectionView.indexPathsForSelectedItems ?? []).isSuperset(of: selectable)
        selectAllButton.setTitle(allSelected ? "Deselect All" : "Select All", for: .normal)
        selectAllButton.isEnabled = !selectable.isEmpty && !isSaving
    }

    /// Items that may be picked in Select mode: anything uploaded (to save) or deletable by you.
    func isSelectable(_ item: GalleryItem) -> Bool {
        item.state == .uploaded || presenter.canDelete(item)
    }

    func selectableIndexPaths() -> [IndexPath] {
        dataSource.snapshot().itemIdentifiers.compactMap { id in
            guard let item = presenter.item(id: id), isSelectable(item) else { return nil }
            return dataSource.indexPath(for: id)
        }
    }

    @objc func selectAllTapped() {
        UISelectionFeedbackGenerator().selectionChanged()
        let selectable = selectableIndexPaths()
        let selected = Set(collectionView.indexPathsForSelectedItems ?? [])
        if selected.isSuperset(of: selectable) {
            selected.forEach { collectionView.deselectItem(at: $0, animated: false) }
        } else {
            selectable.forEach { collectionView.selectItem(at: $0, animated: false, scrollPosition: []) }
        }
        updateSelectionButtons()
    }

    // MARK: Bulk delete

    @objc func deleteSelectedTapped() {
        let selected = selectedItems()
        let ids = selected.filter { presenter.canDelete($0) }.map(\.id)
        guard !ids.isEmpty else { return }

        let noun = ids.count == 1 ? "memory" : "memories"
        var message = "They'll be removed for everyone in this chat. This can't be undone."
        let skipped = selected.count - ids.count
        if skipped > 0 {
            message += "\n\n\(skipped) selected \(skipped == 1 ? "item was" : "items were") shared by others and will be kept."
        }

        let alert = UIAlertController(title: "Delete \(ids.count) \(noun)?",
                                      message: message,
                                      preferredStyle: .alert)
        alert.addAction(UIAlertAction(title: "Cancel", style: .cancel))
        alert.addAction(UIAlertAction(title: "Delete", style: .destructive) { [weak self] _ in
            guard let self else { return }
            self.deleteButton.isEnabled = false
            self.presenter.delete(ids: ids) { [weak self] error in
                guard let self else { return }
                if let error {
                    self.showError(error)
                    self.updateSelectionButtons()
                } else {
                    self.setSelecting(false)
                }
            }
        })
        present(alert, animated: true)
    }

    // MARK: Bulk save to Photos

    @objc func downloadSelectedTapped() {
        let items = selectedItems().filter { $0.state == .uploaded }
        guard !items.isEmpty, !isSaving else { return }
        UIImpactFeedbackGenerator(style: .light).impactOccurred()

        Task { [weak self] in
            guard await MemorySaver.requestAccess() else {
                self?.showPhotosAccessDenied()
                return
            }
            guard let self else { return }

            self.setSaving(true)
            self.updateSavingProgress(done: 0, total: items.count)

            let result = await MemorySaver.save(items) { [weak self] done in
                self?.updateSavingProgress(done: done, total: items.count)
            }

            self.setSaving(false)
            self.finishSaving(saved: result.saved, failed: result.failed)
        }
    }

    func setSaving(_ on: Bool) {
        isSaving = on
        downloadButton.configuration?.showsActivityIndicator = on
        selectButton.isEnabled = !on
        selectAllButton.isEnabled = !on
        collectionView.isUserInteractionEnabled = !on
        updateSelectionButtons()
    }

    func updateSavingProgress(done: Int, total: Int) {
        guard isSaving else { return }
        downloadButton.configuration?.title = total > 1 ? "Saving \(min(done + 1, total)) of \(total)…" : "Saving…"
    }

    func finishSaving(saved: Int, failed: Int) {
        if failed == 0 {
            UINotificationFeedbackGenerator().notificationOccurred(.success)
            setSelecting(false)
            showToast(saved == 1 ? "Saved to Photos" : "\(saved) saved to Photos")
        } else {
            UINotificationFeedbackGenerator().notificationOccurred(.warning)
            setSelecting(false)
            let total = saved + failed
            let alert = UIAlertController(
                title: saved == 0 ? "Couldn't save" : "Saved \(saved) of \(total)",
                message: "\(failed) \(failed == 1 ? "item" : "items") couldn't be downloaded. Check your connection and try again.",
                preferredStyle: .alert)
            alert.addAction(UIAlertAction(title: "OK", style: .default))
            present(alert, animated: true)
        }
    }

    func showPhotosAccessDenied() {
        let alert = UIAlertController(
            title: "Allow access to Photos",
            message: "To save memories, allow TravelDate to add photos in Settings.",
            preferredStyle: .alert)
        alert.addAction(UIAlertAction(title: "Not Now", style: .cancel))
        alert.addAction(UIAlertAction(title: "Open Settings", style: .default) { _ in
            if let url = URL(string: UIApplication.openSettingsURLString) {
                UIApplication.shared.open(url)
            }
        })
        present(alert, animated: true)
    }

    func showToast(_ text: String) {
        let icon = UIImageView(image: UIImage(systemName: "checkmark.circle.fill"))
        icon.tintColor = .systemGreen
        icon.preferredSymbolConfiguration = .init(pointSize: 16, weight: .semibold)
        let label = UILabel()
        label.text = text
        label.font = .systemFont(ofSize: 15, weight: .semibold)
        label.textColor = .white

        let stack = UIStackView(arrangedSubviews: [icon, label])
        stack.spacing = 8
        stack.alignment = .center
        stack.isLayoutMarginsRelativeArrangement = true
        stack.directionalLayoutMargins = .init(top: 12, leading: 18, bottom: 12, trailing: 18)

        let toast = UIView()
        toast.backgroundColor = GalleryTheme.surface
        toast.layer.cornerRadius = 22
        toast.layer.borderWidth = 1
        toast.layer.borderColor = UIColor.white.withAlphaComponent(0.12).cgColor
        toast.alpha = 0
        toast.isUserInteractionEnabled = false
        toast.translatesAutoresizingMaskIntoConstraints = false
        stack.translatesAutoresizingMaskIntoConstraints = false
        toast.addSubview(stack)
        view.addSubview(toast)

        NSLayoutConstraint.activate([
            stack.topAnchor.constraint(equalTo: toast.topAnchor),
            stack.bottomAnchor.constraint(equalTo: toast.bottomAnchor),
            stack.leadingAnchor.constraint(equalTo: toast.leadingAnchor),
            stack.trailingAnchor.constraint(equalTo: toast.trailingAnchor),
            toast.centerXAnchor.constraint(equalTo: view.centerXAnchor),
            toast.bottomAnchor.constraint(equalTo: view.safeAreaLayoutGuide.bottomAnchor, constant: -90),
        ])

        UIAccessibility.post(notification: .announcement, argument: text)
        toast.transform = CGAffineTransform(translationX: 0, y: 12)
        UIView.animate(withDuration: 0.25) {
            toast.alpha = 1
            toast.transform = .identity
        } completion: { _ in
            UIView.animate(withDuration: 0.25, delay: 1.8) {
                toast.alpha = 0
            } completion: { _ in
                toast.removeFromSuperview()
            }
        }
    }

    // MARK: Viewer

    func openViewer(at id: String) {
        let items = presenter.flatItems
        guard let index = items.firstIndex(where: { $0.id == id }) else { return }
        let viewer = GalleryViewerController(items: items, startIndex: index)
        viewer.canDelete = { [weak self] item in self?.presenter.canDelete(item) ?? false }
        viewer.onDelete = { [weak self] item, done in
            guard let self else { done("Something went wrong."); return }
            self.presenter.delete(ids: [item.id], completion: done)
        }
        viewer.modalPresentationStyle = .fullScreen
        viewer.modalTransitionStyle = .crossDissolve
        present(viewer, animated: true)
    }

    func showFailedOptions(for id: String) {
        let sheet = UIAlertController(title: "Upload failed", message: nil, preferredStyle: .actionSheet)
        sheet.addAction(UIAlertAction(title: "Try Again", style: .default) { [weak self] _ in
            self?.presenter.retry(id: id)
        })
        sheet.addAction(UIAlertAction(title: "Remove", style: .destructive) { [weak self] _ in
            self?.presenter.discardFailed(id: id)
        })
        sheet.addAction(UIAlertAction(title: "Cancel", style: .cancel))
        if let popover = sheet.popoverPresentationController {
            popover.sourceView = view
            popover.sourceRect = CGRect(x: view.bounds.midX, y: view.bounds.midY, width: 0, height: 0)
        }
        present(sheet, animated: true)
    }
}

// MARK: - ChatGalleryView

extension ChatGalleryViewController: ChatGalleryView {

    func render(sections: [GallerySection], animated: Bool) {
        var snapshot = NSDiffableDataSourceSnapshot<String, String>()
        for section in sections {
            snapshot.appendSections([section.id])
            snapshot.appendItems(section.items.map(\.id), toSection: section.id)
        }
        // Headers show per-section counts, so refresh them too.
        snapshot.reloadSections(snapshot.sectionIdentifiers.filter {
            dataSource.snapshot().sectionIdentifiers.contains($0)
        })
        dataSource.apply(snapshot, animatingDifferences: animated)
        refreshControl.endRefreshing()
        if isSelecting { updateSelectionButtons() }
    }

    func reloadItem(id: String) {
        var snapshot = dataSource.snapshot()
        guard snapshot.indexOfItem(id) != nil else { return }
        snapshot.reloadItems([id])
        dataSource.apply(snapshot, animatingDifferences: false)
    }

    func showLoading(_ isLoading: Bool) {
        if isLoading && !refreshControl.isRefreshing {
            loadingIndicator.startAnimating()
        } else {
            loadingIndicator.stopAnimating()
        }
        if !isLoading { refreshControl.endRefreshing() }
    }

    func showEmptyState(_ isEmpty: Bool) {
        if isEmpty && isSelecting { setSelecting(false) }
        selectButton.isHidden = isEmpty
        UIView.animate(withDuration: 0.2) {
            self.emptyView.isHidden = !isEmpty
            self.emptyView.alpha = isEmpty ? 1 : 0
            self.addButton.alpha = (isEmpty || self.isSelecting) ? 0 : 1    // empty state has its own CTA
        }
    }

    func updateSummary(_ text: String) {
        summaryLabel.text = roomTitle.isEmpty ? text : "\(roomTitle) · \(text)"
    }

    func showError(_ message: String) {
        refreshControl.endRefreshing()
        let alert = UIAlertController(title: "Something went wrong", message: message, preferredStyle: .alert)
        alert.addAction(UIAlertAction(title: "OK", style: .default))
        present(alert, animated: true)
    }
}

// MARK: - UICollectionViewDelegate

extension ChatGalleryViewController: UICollectionViewDelegate {

    /// In Select mode, uploaded items can be picked (to save), plus anything you're allowed to delete.
    func collectionView(_ collectionView: UICollectionView, shouldSelectItemAt indexPath: IndexPath) -> Bool {
        guard isSelecting else { return true }
        guard let id = dataSource.itemIdentifier(for: indexPath),
              let item = presenter.item(id: id) else { return false }
        return isSelectable(item)
    }

    func collectionView(_ collectionView: UICollectionView, didDeselectItemAt indexPath: IndexPath) {
        if isSelecting { updateSelectionButtons() }
    }

    func collectionView(_ collectionView: UICollectionView, didSelectItemAt indexPath: IndexPath) {
        if isSelecting {
            updateSelectionButtons()
            return
        }
        // Normal mode: a tap is an action, not a selection.
        collectionView.deselectItem(at: indexPath, animated: false)

        guard let id = dataSource.itemIdentifier(for: indexPath),
              let item = presenter.item(id: id) else { return }
        switch item.state {
        case .uploaded:  openViewer(at: id)
        case .failed:    showFailedOptions(for: id)
        case .uploading: break
        }
    }

    func scrollViewDidScroll(_ scrollView: UIScrollView) {
        let remaining = scrollView.contentSize.height - scrollView.contentOffset.y - scrollView.bounds.height
        if remaining < 600 { presenter.loadMoreIfNeeded() }
    }
}

// MARK: - PHPickerViewControllerDelegate

extension ChatGalleryViewController: PHPickerViewControllerDelegate {

    func picker(_ picker: PHPickerViewController, didFinishPicking results: [PHPickerResult]) {
        picker.dismiss(animated: true)

        for result in results {
            let provider = result.itemProvider

            if provider.hasItemConformingToTypeIdentifier(UTType.movie.identifier) {
                // The picker's file is deleted when this callback returns — copy it first.
                provider.loadFileRepresentation(forTypeIdentifier: UTType.movie.identifier) { [weak self] url, _ in
                    guard let url else { return }
                    let copy = FileManager.default.temporaryDirectory
                        .appendingPathComponent(UUID().uuidString)
                        .appendingPathExtension(url.pathExtension.isEmpty ? "mov" : url.pathExtension)
                    do {
                        try FileManager.default.copyItem(at: url, to: copy)
                    } catch {
                        return
                    }
                    DispatchQueue.main.async {
                        self?.presenter.upload(videoAt: copy)
                    }
                }
            } else if provider.canLoadObject(ofClass: UIImage.self) {
                provider.loadObject(ofClass: UIImage.self) { [weak self] object, _ in
                    guard let image = object as? UIImage else { return }
                    DispatchQueue.main.async {
                        self?.presenter.upload(photo: image)
                    }
                }
            }
        }
    }
}

// MARK: - Camera capture

extension ChatGalleryViewController: UIImagePickerControllerDelegate, UINavigationControllerDelegate {

    func imagePickerControllerDidCancel(_ picker: UIImagePickerController) {
        picker.dismiss(animated: true)
    }

    func imagePickerController(_ picker: UIImagePickerController,
                               didFinishPickingMediaWithInfo info: [UIImagePickerController.InfoKey: Any]) {
        picker.dismiss(animated: true)

        let mediaType = info[.mediaType] as? String
        if mediaType == UTType.movie.identifier, let url = info[.mediaURL] as? URL {
            // The camera's temp file can be cleaned up by the system — keep our own copy.
            let copy = FileManager.default.temporaryDirectory
                .appendingPathComponent(UUID().uuidString)
                .appendingPathExtension(url.pathExtension.isEmpty ? "mov" : url.pathExtension)
            do {
                try FileManager.default.copyItem(at: url, to: copy)
                presenter.upload(videoAt: copy)
            } catch {
                showError("Couldn't use that video. Please try again.")
            }
        } else if let image = (info[.editedImage] ?? info[.originalImage]) as? UIImage {
            presenter.upload(photo: image)
        }
    }
}

// MARK: - Save to Photos

/// Downloads original files and adds them to the user's photo library (add-only access).
private enum MemorySaver {

    /// How many downloads run at once.
    private static let maxConcurrent = 3

    static func requestAccess() async -> Bool {
        let status = await PHPhotoLibrary.requestAuthorization(for: .addOnly)
        return status == .authorized || status == .limited
    }

    /// Saves every item; `progress` is called on the main actor with the number finished so far.
    static func save(_ items: [GalleryItem],
                     progress: @escaping @MainActor (Int) -> Void) async -> (saved: Int, failed: Int) {
        var saved = 0
        var failed = 0

        await withTaskGroup(of: Bool.self) { group in
            var iterator = items.makeIterator()
            for _ in 0..<min(maxConcurrent, items.count) {
                if let item = iterator.next() {
                    group.addTask { await saveOne(item) }
                }
            }
            for await ok in group {
                if ok { saved += 1 } else { failed += 1 }
                await progress(saved + failed)
                if let next = iterator.next() {
                    group.addTask { await saveOne(next) }
                }
            }
        }
        return (saved, failed)
    }

    private static func saveOne(_ item: GalleryItem) async -> Bool {
        do {
            let (file, isTemp) = try await sourceFile(for: item)
            defer { if isTemp { try? FileManager.default.removeItem(at: file) } }

            let resourceType: PHAssetResourceType = item.kind == .video ? .video : .photo
            do {
                try await PHPhotoLibrary.shared().performChanges {
                    let request = PHAssetCreationRequest.forAsset()
                    request.addResource(with: resourceType, fileURL: file, options: nil)
                }
            } catch let saveError where item.kind == .photo {
                // Formats Photos won't import directly (e.g. WebP) — decode and re-encode.
                guard let image = UIImage(contentsOfFile: file.path) else { throw saveError }
                try await PHPhotoLibrary.shared().performChanges {
                    _ = PHAssetChangeRequest.creationRequestForAsset(from: image)
                }
            }
            return true
        } catch {
            print("❌ MEMORY SAVE FAILED:", item.id, error.localizedDescription)
            return false
        }
    }

    /// A local file for the item: downloaded original, else local video, else local preview image.
    private static func sourceFile(for item: GalleryItem) async throws -> (url: URL, isTemp: Bool) {
        if let remote = item.remoteURL, let url = ChatMediaURL.resolved(remote) {
            let (downloaded, response) = try await URLSession.shared.download(from: url)
            if let http = response as? HTTPURLResponse, !(200..<300).contains(http.statusCode) {
                try? FileManager.default.removeItem(at: downloaded)
                throw URLError(.badServerResponse)
            }
            let destination = tempURL(extension: fileExtension(for: url, response: response, isVideo: item.kind == .video))
            try FileManager.default.moveItem(at: downloaded, to: destination)
            return (destination, true)
        }

        if item.kind == .video, let local = item.localVideoURL,
           FileManager.default.fileExists(atPath: local.path) {
            return (local, false)
        }

        if item.kind == .photo, let preview = item.localPreview,
           let data = preview.jpegData(compressionQuality: 0.95) {
            let destination = tempURL(extension: "jpg")
            try data.write(to: destination)
            return (destination, true)
        }

        throw URLError(.fileDoesNotExist)
    }

    /// Photos picks the format from the file extension, so make sure there is a correct one.
    private static func fileExtension(for url: URL, response: URLResponse, isVideo: Bool) -> String {
        let fromPath = url.pathExtension.lowercased()
        if !fromPath.isEmpty { return fromPath }
        if let mime = response.mimeType,
           let ext = UTType(mimeType: mime)?.preferredFilenameExtension {
            return ext
        }
        return isVideo ? "mp4" : "jpg"
    }

    private static func tempURL(extension ext: String) -> URL {
        FileManager.default.temporaryDirectory
            .appendingPathComponent(UUID().uuidString)
            .appendingPathExtension(ext)
    }
}

// MARK: - Grid Cell

private final class GalleryCell: UICollectionViewCell {

    static let reuseId = "GalleryCell"

    private let imageView = UIImageView()
    private let videoGradient = CAGradientLayer()
    private let videoBadge = UIStackView()
    private let playIcon = UIImageView(image: UIImage(systemName: "play.fill"))
    private let durationLabel = UILabel()
    private let overlay = UIView()
    private let spinner = UIActivityIndicatorView(style: .medium)
    private let failedIcon = UIImageView(image: UIImage(systemName: "exclamationmark.arrow.circlepath"))
    private let checkView = UIImageView(image: UIImage(systemName: "checkmark.circle.fill"))

    private var representedId: String?

    override var isSelected: Bool {
        didSet {
            checkView.isHidden = !isSelected
            contentView.layer.borderWidth = isSelected ? 2 : 0
        }
    }

    override init(frame: CGRect) {
        super.init(frame: frame)

        contentView.layer.cornerRadius = 6
        contentView.clipsToBounds = true
        contentView.backgroundColor = GalleryTheme.surface

        imageView.contentMode = .scaleAspectFill
        imageView.clipsToBounds = true

        videoGradient.colors = [UIColor.clear.cgColor, UIColor.black.withAlphaComponent(0.55).cgColor]
        videoGradient.locations = [0.55, 1]

        playIcon.tintColor = .white
        playIcon.preferredSymbolConfiguration = .init(pointSize: 10, weight: .bold)
        durationLabel.font = .monospacedDigitSystemFont(ofSize: 11, weight: .semibold)
        durationLabel.textColor = .white
        videoBadge.axis = .horizontal
        videoBadge.spacing = 4
        videoBadge.alignment = .center
        videoBadge.addArrangedSubview(playIcon)
        videoBadge.addArrangedSubview(durationLabel)

        overlay.backgroundColor = UIColor.black.withAlphaComponent(0.45)
        spinner.color = .white
        failedIcon.tintColor = .white
        failedIcon.contentMode = .scaleAspectFit
        failedIcon.preferredSymbolConfiguration = .init(pointSize: 22, weight: .semibold)

        [imageView, overlay].forEach {
            $0.translatesAutoresizingMaskIntoConstraints = false
            contentView.addSubview($0)
        }
        imageView.layer.addSublayer(videoGradient)
        [videoBadge, spinner, failedIcon, checkView].forEach {
            $0.translatesAutoresizingMaskIntoConstraints = false
            contentView.addSubview($0)
        }

        checkView.tintColor = GalleryTheme.accent
        checkView.backgroundColor = .white
        checkView.layer.cornerRadius = 11
        checkView.clipsToBounds = true
        checkView.isHidden = true
        contentView.layer.borderColor = GalleryTheme.accent.cgColor
        NSLayoutConstraint.activate([
            checkView.topAnchor.constraint(equalTo: contentView.topAnchor, constant: 6),
            checkView.trailingAnchor.constraint(equalTo: contentView.trailingAnchor, constant: -6),
            checkView.widthAnchor.constraint(equalToConstant: 22),
            checkView.heightAnchor.constraint(equalToConstant: 22),
        ])

        NSLayoutConstraint.activate([
            imageView.topAnchor.constraint(equalTo: contentView.topAnchor),
            imageView.leadingAnchor.constraint(equalTo: contentView.leadingAnchor),
            imageView.trailingAnchor.constraint(equalTo: contentView.trailingAnchor),
            imageView.bottomAnchor.constraint(equalTo: contentView.bottomAnchor),

            overlay.topAnchor.constraint(equalTo: contentView.topAnchor),
            overlay.leadingAnchor.constraint(equalTo: contentView.leadingAnchor),
            overlay.trailingAnchor.constraint(equalTo: contentView.trailingAnchor),
            overlay.bottomAnchor.constraint(equalTo: contentView.bottomAnchor),

            videoBadge.leadingAnchor.constraint(equalTo: contentView.leadingAnchor, constant: 7),
            videoBadge.bottomAnchor.constraint(equalTo: contentView.bottomAnchor, constant: -6),

            spinner.centerXAnchor.constraint(equalTo: contentView.centerXAnchor),
            spinner.centerYAnchor.constraint(equalTo: contentView.centerYAnchor),
            failedIcon.centerXAnchor.constraint(equalTo: contentView.centerXAnchor),
            failedIcon.centerYAnchor.constraint(equalTo: contentView.centerYAnchor),
        ])

        isAccessibilityElement = true
    }

    required init?(coder: NSCoder) { fatalError("init(coder:) not used") }

    override func layoutSubviews() {
        super.layoutSubviews()
        CATransaction.begin()
        CATransaction.setDisableActions(true)
        videoGradient.frame = contentView.bounds
        CATransaction.commit()
    }

    override func prepareForReuse() {
        super.prepareForReuse()
        representedId = nil
        imageView.kf.cancelDownloadTask()
        imageView.image = nil
    }

    override var isHighlighted: Bool {
        didSet {
            UIView.animate(withDuration: 0.15) {
                self.transform = self.isHighlighted ? CGAffineTransform(scaleX: 0.96, y: 0.96) : .identity
            }
        }
    }

    func configure(with item: GalleryItem) {
        representedId = item.id

        // Image
        if let preview = item.localPreview {
            imageView.image = preview
        } else if let remote = item.remoteURL {
            switch item.kind {
            case .photo:
                if let url = ChatMediaURL.resolved(remote) {
                    let size = CGSize(width: 300, height: 300)
                    imageView.kf.setImage(with: url, options: [
                        .processor(DownsamplingImageProcessor(size: size)),
                        .scaleFactor(UIScreen.main.scale),
                        .cacheOriginalImage,
                        .transition(.fade(0.2)),
                    ])
                }
            case .video:
                let id = item.id
                ChatVideoThumbnailLoader.loadRemote(remote) { [weak self] thumbnail in
                    guard let self, self.representedId == id else { return }   // cell was reused
                    UIView.transition(with: self.imageView, duration: 0.2, options: .transitionCrossDissolve) {
                        self.imageView.image = thumbnail
                    }
                }
            }
        }

        // Video badge
        let isVideo = item.kind == .video
        videoBadge.isHidden = !isVideo
        videoGradient.isHidden = !isVideo
        durationLabel.text = item.videoDuration.map(Self.format(duration:))
        durationLabel.isHidden = item.videoDuration == nil

        // Upload state
        switch item.state {
        case .uploaded:
            overlay.isHidden = true
            spinner.stopAnimating()
            failedIcon.isHidden = true
        case .uploading:
            overlay.isHidden = false
            spinner.startAnimating()
            failedIcon.isHidden = true
        case .failed:
            overlay.isHidden = false
            spinner.stopAnimating()
            failedIcon.isHidden = false
        }

        let kindText = isVideo ? "Video" : "Photo"
        let byText = item.isMine ? "by you" : (item.senderName.isEmpty ? "" : "by \(item.senderName)")
        switch item.state {
        case .uploaded:  accessibilityLabel = "\(kindText) \(byText)"
        case .uploading: accessibilityLabel = "\(kindText), uploading"
        case .failed:    accessibilityLabel = "\(kindText), upload failed. Double-tap for options."
        }
        accessibilityTraits = .button
    }

    static func format(duration seconds: Int) -> String {
        String(format: "%d:%02d", seconds / 60, seconds % 60)
    }
}

// MARK: - Section Header

private final class GallerySectionHeader: UICollectionReusableView {

    static let reuseId = "GallerySectionHeader"
    private let titleLabel = UILabel()
    private let countLabel = UILabel()

    override init(frame: CGRect) {
        super.init(frame: frame)
        titleLabel.font = .systemFont(ofSize: 17, weight: .semibold)
        titleLabel.textColor = .white
        countLabel.font = .systemFont(ofSize: 13, weight: .medium)
        countLabel.textColor = GalleryTheme.secondaryText

        let stack = UIStackView(arrangedSubviews: [titleLabel, UIView(), countLabel])
        stack.alignment = .lastBaseline
        stack.translatesAutoresizingMaskIntoConstraints = false
        addSubview(stack)
        NSLayoutConstraint.activate([
            stack.leadingAnchor.constraint(equalTo: leadingAnchor, constant: 4),
            stack.trailingAnchor.constraint(equalTo: trailingAnchor, constant: -4),
            stack.bottomAnchor.constraint(equalTo: bottomAnchor, constant: -8),
        ])
    }

    required init?(coder: NSCoder) { fatalError("init(coder:) not used") }

    func configure(title: String, count: Int) {
        titleLabel.text = title
        countLabel.text = "\(count)"
    }
}

// MARK: - Filter Pills

private final class FilterPillBar: UIStackView {

    var onSelect: ((GalleryFilter) -> Void)?
    private let filters: [GalleryFilter]
    private var buttons: [UIButton] = []

    init(filters: [GalleryFilter]) {
        self.filters = filters
        super.init(frame: .zero)
        axis = .horizontal
        spacing = 8

        for (index, filter) in filters.enumerated() {
            let button = UIButton(type: .system)
            button.tag = index
            button.setTitle(filter.title, for: .normal)
            button.titleLabel?.font = .systemFont(ofSize: 14, weight: .semibold)
            button.contentEdgeInsets = UIEdgeInsets(top: 0, left: 16, bottom: 0, right: 16)
            button.layer.cornerRadius = 18
            button.layer.borderWidth = 1
            button.addTarget(self, action: #selector(tapped(_:)), for: .touchUpInside)
            addArrangedSubview(button)
            buttons.append(button)
        }
        select(index: 0)
    }

    required init(coder: NSCoder) { fatalError("init(coder:) not used") }

    @objc private func tapped(_ sender: UIButton) {
        select(index: sender.tag)
        onSelect?(filters[sender.tag])
    }

    private func select(index: Int) {
        for (i, button) in buttons.enumerated() {
            let selected = i == index
            UIView.animate(withDuration: 0.2) {
                button.backgroundColor = selected ? .white : UIColor.white.withAlphaComponent(0.06)
                button.layer.borderColor = (selected ? UIColor.white : UIColor.white.withAlphaComponent(0.12)).cgColor
            }
            button.setTitleColor(selected ? .black : .white, for: .normal)
            button.accessibilityTraits = selected ? [.button, .selected] : .button
        }
    }
}

// MARK: - Empty State

private final class GalleryEmptyView: UIView {

    var onAdd: (() -> Void)?

    override init(frame: CGRect) {
        super.init(frame: frame)

        let iconBackground = UIView()
        iconBackground.backgroundColor = GalleryTheme.accent.withAlphaComponent(0.12)
        iconBackground.layer.cornerRadius = 40
        let icon = UIImageView(image: UIImage(systemName: "photo.on.rectangle.angled"))
        icon.tintColor = GalleryTheme.accent
        icon.preferredSymbolConfiguration = .init(pointSize: 32, weight: .medium)
        icon.translatesAutoresizingMaskIntoConstraints = false
        iconBackground.addSubview(icon)

        let title = UILabel()
        title.text = "No memories yet"
        title.font = .systemFont(ofSize: 20, weight: .bold)
        title.textColor = .white
        title.textAlignment = .center

        let message = UILabel()
        message.text = "Got photos or videos? Share your trips highlights with everyone in the chat !"
        message.font = .systemFont(ofSize: 15)
        message.textColor = GalleryTheme.secondaryText
        message.textAlignment = .center
        message.numberOfLines = 0

        var config = UIButton.Configuration.filled()
        config.title = "Add memories"
        config.image = UIImage(systemName: "plus")
        config.imagePadding = 6
        config.baseBackgroundColor = GalleryTheme.accent
        config.baseForegroundColor = .white
        config.cornerStyle = .capsule
        config.contentInsets = .init(top: 12, leading: 22, bottom: 12, trailing: 22)
        let button = UIButton(configuration: config)
        button.addTarget(self, action: #selector(addTapped), for: .touchUpInside)

        let stack = UIStackView(arrangedSubviews: [iconBackground, title, message, button])
        stack.axis = .vertical
        stack.alignment = .center
        stack.spacing = 12
        stack.setCustomSpacing(20, after: iconBackground)
        stack.setCustomSpacing(24, after: message)
        stack.translatesAutoresizingMaskIntoConstraints = false
        addSubview(stack)

        NSLayoutConstraint.activate([
            iconBackground.widthAnchor.constraint(equalToConstant: 80),
            iconBackground.heightAnchor.constraint(equalToConstant: 80),
            icon.centerXAnchor.constraint(equalTo: iconBackground.centerXAnchor),
            icon.centerYAnchor.constraint(equalTo: iconBackground.centerYAnchor),

            stack.topAnchor.constraint(equalTo: topAnchor),
            stack.leadingAnchor.constraint(equalTo: leadingAnchor),
            stack.trailingAnchor.constraint(equalTo: trailingAnchor),
            stack.bottomAnchor.constraint(equalTo: bottomAnchor),
        ])
    }

    required init?(coder: NSCoder) { fatalError("init(coder:) not used") }

    @objc private func addTapped() { onAdd?() }
}

// MARK: - Full-screen Viewer

/// Swipe between memories, pinch to zoom photos, tap play for videos, share.
private final class GalleryViewerController: UIViewController {

    private var items: [GalleryItem]
    private var currentIndex: Int

    /// Set by the gallery. Decide whether the trash icon shows / perform the delete.
    var canDelete: ((GalleryItem) -> Bool)?
    var onDelete: ((GalleryItem, @escaping (String?) -> Void) -> Void)?

    private let deleteButton = UIButton(type: .system)
    private var playerStatusObservation: NSKeyValueObservation?

    private lazy var pager: UICollectionView = {
        let layout = UICollectionViewFlowLayout()
        layout.scrollDirection = .horizontal
        layout.minimumLineSpacing = 0
        let cv = UICollectionView(frame: .zero, collectionViewLayout: layout)
        cv.isPagingEnabled = true
        cv.showsHorizontalScrollIndicator = false
        cv.backgroundColor = .black
        cv.contentInsetAdjustmentBehavior = .never
        cv.dataSource = self
        cv.delegate = self
        cv.register(ViewerCell.self, forCellWithReuseIdentifier: ViewerCell.reuseId)
        return cv
    }()

    private let topBar = UIView()
    private let closeButton = UIButton(type: .system)
    private let shareButton = UIButton(type: .system)
    private let senderLabel = UILabel()
    private let dateLabel = UILabel()
    private var didScrollToStart = false

    private let dateFormatter: DateFormatter = {
        let f = DateFormatter()
        f.dateStyle = .medium
        f.timeStyle = .short
        return f
    }()

    init(items: [GalleryItem], startIndex: Int) {
        self.items = items
        self.currentIndex = startIndex
        super.init(nibName: nil, bundle: nil)
    }

    required init?(coder: NSCoder) { fatalError("init(coder:) not used") }

    override var prefersStatusBarHidden: Bool { true }

    override func viewDidLoad() {
        super.viewDidLoad()
        view.backgroundColor = .black

        let gradient = CAGradientLayer()
        gradient.colors = [UIColor.black.withAlphaComponent(0.7).cgColor, UIColor.clear.cgColor]
        gradient.frame = CGRect(x: 0, y: 0, width: UIScreen.main.bounds.width, height: 130)
        topBar.layer.addSublayer(gradient)
        topBar.isUserInteractionEnabled = true

        for (button, symbol, label) in [(closeButton, "xmark", "Close"),
                                        (shareButton, "square.and.arrow.up", "Share"),
                                        (deleteButton, "trash", "Delete")] {
            button.setImage(UIImage(systemName: symbol), for: .normal)
            button.tintColor = .white
            button.backgroundColor = UIColor.white.withAlphaComponent(0.15)
            button.layer.cornerRadius = 18
            button.accessibilityLabel = label
        }
        closeButton.addTarget(self, action: #selector(closeTapped), for: .touchUpInside)
        shareButton.addTarget(self, action: #selector(shareTapped), for: .touchUpInside)
        deleteButton.addTarget(self, action: #selector(deleteTapped), for: .touchUpInside)
        deleteButton.isHidden = true

        senderLabel.font = .systemFont(ofSize: 15, weight: .semibold)
        senderLabel.textColor = .white
        senderLabel.textAlignment = .center
        dateLabel.font = .systemFont(ofSize: 12, weight: .medium)
        dateLabel.textColor = UIColor.white.withAlphaComponent(0.7)
        dateLabel.textAlignment = .center
        let infoStack = UIStackView(arrangedSubviews: [senderLabel, dateLabel])
        infoStack.axis = .vertical
        infoStack.spacing = 2

        [pager, topBar].forEach {
            $0.translatesAutoresizingMaskIntoConstraints = false
            view.addSubview($0)
        }
        [closeButton, shareButton, deleteButton, infoStack].forEach {
            $0.translatesAutoresizingMaskIntoConstraints = false
            topBar.addSubview($0)
        }

        NSLayoutConstraint.activate([
            pager.topAnchor.constraint(equalTo: view.topAnchor),
            pager.leadingAnchor.constraint(equalTo: view.leadingAnchor),
            pager.trailingAnchor.constraint(equalTo: view.trailingAnchor),
            pager.bottomAnchor.constraint(equalTo: view.bottomAnchor),

            topBar.topAnchor.constraint(equalTo: view.topAnchor),
            topBar.leadingAnchor.constraint(equalTo: view.leadingAnchor),
            topBar.trailingAnchor.constraint(equalTo: view.trailingAnchor),
            topBar.heightAnchor.constraint(equalToConstant: 130),

            closeButton.topAnchor.constraint(equalTo: view.safeAreaLayoutGuide.topAnchor, constant: 8),
            closeButton.leadingAnchor.constraint(equalTo: view.leadingAnchor, constant: 16),
            closeButton.widthAnchor.constraint(equalToConstant: 36),
            closeButton.heightAnchor.constraint(equalToConstant: 36),

            shareButton.centerYAnchor.constraint(equalTo: closeButton.centerYAnchor),
            shareButton.trailingAnchor.constraint(equalTo: view.trailingAnchor, constant: -16),
            shareButton.widthAnchor.constraint(equalToConstant: 36),
            shareButton.heightAnchor.constraint(equalToConstant: 36),

            deleteButton.centerYAnchor.constraint(equalTo: closeButton.centerYAnchor),
            deleteButton.trailingAnchor.constraint(equalTo: shareButton.leadingAnchor, constant: -10),
            deleteButton.widthAnchor.constraint(equalToConstant: 36),
            deleteButton.heightAnchor.constraint(equalToConstant: 36),

            infoStack.centerYAnchor.constraint(equalTo: closeButton.centerYAnchor),
            infoStack.centerXAnchor.constraint(equalTo: view.centerXAnchor),
            infoStack.leadingAnchor.constraint(greaterThanOrEqualTo: closeButton.trailingAnchor, constant: 12),
        ])

        // Tap to show/hide the top bar; swipe down to close.
        let tap = UITapGestureRecognizer(target: self, action: #selector(toggleChrome))
        pager.addGestureRecognizer(tap)
        let swipeDown = UISwipeGestureRecognizer(target: self, action: #selector(closeTapped))
        swipeDown.direction = .down
        view.addGestureRecognizer(swipeDown)

        updateInfo()
    }

    override func viewDidLayoutSubviews() {
        super.viewDidLayoutSubviews()
        (pager.collectionViewLayout as? UICollectionViewFlowLayout)?.itemSize = view.bounds.size
        if !didScrollToStart, items.indices.contains(currentIndex) {
            didScrollToStart = true
            pager.layoutIfNeeded()
            pager.scrollToItem(at: IndexPath(item: currentIndex, section: 0), at: .centeredHorizontally, animated: false)
        }
    }

    private func updateInfo() {
        guard items.indices.contains(currentIndex) else { return }
        let item = items[currentIndex]
        senderLabel.text = item.isMine ? "You" : (item.senderName.isEmpty ? "Traveler" : item.senderName)
        dateLabel.text = "\(dateFormatter.string(from: item.createdAt)) · \(currentIndex + 1) of \(items.count)"
        deleteButton.isHidden = !(canDelete?(item) ?? false)
    }

    @objc private func toggleChrome() {
        // On a video page, tapping anywhere plays it (not just the small play button).
        if items.indices.contains(currentIndex), items[currentIndex].kind == .video {
            playVideo(items[currentIndex])
            return
        }
        UIView.animate(withDuration: 0.2) { self.topBar.alpha = self.topBar.alpha > 0 ? 0 : 1 }
    }

    // MARK: Video playback

    fileprivate func playVideo(_ item: GalleryItem) {
        let url = item.localVideoURL ?? item.remoteURL.flatMap { ChatMediaURL.resolved($0) }
        guard let url else {
            print("❌ MEMORY VIDEO: no playable URL for", item.id, item.remoteURL ?? "nil")
            return
        }
        print("▶️ MEMORY VIDEO:", url.absoluteString)

        // Without this, video is silent when the phone's ring/silent switch is on.
        try? AVAudioSession.sharedInstance().setCategory(.playback, mode: .moviePlayback)

        let player = AVPlayer(url: url)
        playerStatusObservation = player.currentItem?.observe(\.status, options: [.new]) { playerItem, _ in
            if playerItem.status == .failed {
                print("❌ MEMORY VIDEO FAILED:", url.absoluteString,
                      playerItem.error?.localizedDescription ?? "unknown error")
            }
        }

        let controller = AVPlayerViewController()
        controller.player = player
        present(controller, animated: true) {
            player.play()
        }
    }

    // MARK: Single delete

    @objc private func deleteTapped() {
        guard items.indices.contains(currentIndex) else { return }
        let item = items[currentIndex]

        let alert = UIAlertController(title: "Delete this memory?",
                                      message: "It will be removed for everyone in this chat.",
                                      preferredStyle: .alert)
        alert.addAction(UIAlertAction(title: "Cancel", style: .cancel))
        alert.addAction(UIAlertAction(title: "Delete", style: .destructive) { [weak self] _ in
            guard let self else { return }
            self.deleteButton.isEnabled = false
            self.onDelete?(item) { [weak self] error in
                guard let self else { return }
                self.deleteButton.isEnabled = true
                if let error {
                    let failed = UIAlertController(title: "Couldn't delete", message: error, preferredStyle: .alert)
                    failed.addAction(UIAlertAction(title: "OK", style: .default))
                    self.present(failed, animated: true)
                } else {
                    self.removeItem(id: item.id)
                }
            }
        })
        present(alert, animated: true)
    }

    private func removeItem(id: String) {
        guard let index = items.firstIndex(where: { $0.id == id }) else { return }
        items.remove(at: index)
        guard !items.isEmpty else {
            dismiss(animated: true)
            return
        }
        currentIndex = min(index, items.count - 1)
        pager.reloadData()
        pager.layoutIfNeeded()
        pager.scrollToItem(at: IndexPath(item: currentIndex, section: 0), at: .centeredHorizontally, animated: false)
        updateInfo()
    }

    @objc private func closeTapped() {
        dismiss(animated: true)
    }

    @objc private func shareTapped() {
        guard items.indices.contains(currentIndex) else { return }
        let item = items[currentIndex]
        var shareItems: [Any] = []

        if item.kind == .photo,
           let cell = pager.cellForItem(at: IndexPath(item: currentIndex, section: 0)) as? ViewerCell,
           let image = cell.currentImage {
            shareItems = [image]                    // lets the user "Save Image" too
        } else if let remote = item.remoteURL, let url = ChatMediaURL.resolved(remote) {
            shareItems = [url]
        }
        guard !shareItems.isEmpty else { return }

        let activity = UIActivityViewController(activityItems: shareItems, applicationActivities: nil)
        activity.popoverPresentationController?.sourceView = shareButton
        present(activity, animated: true)
    }
}

extension GalleryViewerController: UICollectionViewDataSource, UICollectionViewDelegate {

    func collectionView(_ collectionView: UICollectionView, numberOfItemsInSection section: Int) -> Int {
        items.count
    }

    func collectionView(_ collectionView: UICollectionView, cellForItemAt indexPath: IndexPath) -> UICollectionViewCell {
        let cell = collectionView.dequeueReusableCell(withReuseIdentifier: ViewerCell.reuseId, for: indexPath)
        if let viewerCell = cell as? ViewerCell {
            viewerCell.configure(with: items[indexPath.item])
            viewerCell.onPlay = { [weak self] item in
                self?.playVideo(item)
            }
        }
        return cell
    }

    func scrollViewDidEndDecelerating(_ scrollView: UIScrollView) {
        guard scrollView === pager, scrollView.bounds.width > 0 else { return }
        currentIndex = Int(round(scrollView.contentOffset.x / scrollView.bounds.width))
        updateInfo()
    }
}

// MARK: - Viewer Cell (zoomable photo / video poster)

private final class ViewerCell: UICollectionViewCell, UIScrollViewDelegate {

    static let reuseId = "ViewerCell"
    var onPlay: ((GalleryItem) -> Void)?

    private let zoomView = UIScrollView()
    private let imageView = UIImageView()
    private let playButton = UIButton(type: .system)
    private var item: GalleryItem?

    var currentImage: UIImage? { imageView.image }

    override init(frame: CGRect) {
        super.init(frame: frame)

        zoomView.minimumZoomScale = 1
        zoomView.maximumZoomScale = 4
        zoomView.delegate = self
        zoomView.showsVerticalScrollIndicator = false
        zoomView.showsHorizontalScrollIndicator = false
        zoomView.contentInsetAdjustmentBehavior = .never

        imageView.contentMode = .scaleAspectFit
        imageView.clipsToBounds = true

        var config = UIButton.Configuration.filled()
        config.image = UIImage(systemName: "play.fill",
                               withConfiguration: UIImage.SymbolConfiguration(pointSize: 26, weight: .bold))
        config.baseBackgroundColor = UIColor.white.withAlphaComponent(0.2)
        config.baseForegroundColor = .white
        config.cornerStyle = .capsule
        playButton.configuration = config
        playButton.accessibilityLabel = "Play video"
        playButton.addTarget(self, action: #selector(playTapped), for: .touchUpInside)

        let doubleTap = UITapGestureRecognizer(target: self, action: #selector(doubleTapped(_:)))
        doubleTap.numberOfTapsRequired = 2
        zoomView.addGestureRecognizer(doubleTap)

        [zoomView, playButton].forEach {
            $0.translatesAutoresizingMaskIntoConstraints = false
            contentView.addSubview($0)
        }
        zoomView.addSubview(imageView)

        NSLayoutConstraint.activate([
            zoomView.topAnchor.constraint(equalTo: contentView.topAnchor),
            zoomView.leadingAnchor.constraint(equalTo: contentView.leadingAnchor),
            zoomView.trailingAnchor.constraint(equalTo: contentView.trailingAnchor),
            zoomView.bottomAnchor.constraint(equalTo: contentView.bottomAnchor),

            playButton.centerXAnchor.constraint(equalTo: contentView.centerXAnchor),
            playButton.centerYAnchor.constraint(equalTo: contentView.centerYAnchor),
            playButton.widthAnchor.constraint(equalToConstant: 72),
            playButton.heightAnchor.constraint(equalToConstant: 72),
        ])
    }

    required init?(coder: NSCoder) { fatalError("init(coder:) not used") }

    override func layoutSubviews() {
        super.layoutSubviews()
        if zoomView.zoomScale == 1 {
            imageView.frame = zoomView.bounds
        }
    }

    override func prepareForReuse() {
        super.prepareForReuse()
        imageView.kf.cancelDownloadTask()
        imageView.image = nil
        zoomView.setZoomScale(1, animated: false)
        item = nil
    }

    func configure(with item: GalleryItem) {
        self.item = item
        let isVideo = item.kind == .video
        playButton.isHidden = !isVideo
        zoomView.isScrollEnabled = !isVideo
        zoomView.maximumZoomScale = isVideo ? 1 : 4

        if let preview = item.localPreview {
            imageView.image = preview
            return
        }
        guard let remote = item.remoteURL else { return }

        switch item.kind {
        case .photo:
            if let url = ChatMediaURL.resolved(remote) {
                imageView.kf.indicatorType = .activity
                imageView.kf.setImage(with: url, options: [.transition(.fade(0.2))])
            }
        case .video:
            let id = item.id
            ChatVideoThumbnailLoader.loadRemote(remote) { [weak self] thumbnail in
                guard let self, self.item?.id == id else { return }
                self.imageView.image = thumbnail
            }
        }
    }

    func viewForZooming(in scrollView: UIScrollView) -> UIView? {
        item?.kind == .photo ? imageView : nil
    }

    @objc private func doubleTapped(_ gesture: UITapGestureRecognizer) {
        guard item?.kind == .photo else { return }
        if zoomView.zoomScale > 1 {
            zoomView.setZoomScale(1, animated: true)
        } else {
            let point = gesture.location(in: imageView)
            let size = CGSize(width: zoomView.bounds.width / 2.5, height: zoomView.bounds.height / 2.5)
            zoomView.zoom(to: CGRect(origin: CGPoint(x: point.x - size.width / 2, y: point.y - size.height / 2),
                                     size: size), animated: true)
        }
    }

    @objc private func playTapped() {
        guard let item else { return }
        onPlay?(item)
    }
}

// MARK: - Helpers

private extension Array {
    subscript(safe index: Int) -> Element? {
        indices.contains(index) ? self[index] : nil
    }
}
