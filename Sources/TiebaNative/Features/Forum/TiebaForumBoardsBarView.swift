import UIKit

/// 吧页吸顶板块栏：自写横向 UICollectionView + 玻璃胶囊（不引入 JXSegmentedView）。
///
/// iOS 26 走 `UIGlassContainerEffect` 容器 + 每颗胶囊 `UIGlassEffect`（选中态用 tint 区分）；
/// 更低系统回落到 `UIBlurEffect(.systemUltraThinMaterial)` 容器 + 实色胶囊。
/// 只负责「展示 / 选中 / 点击回传」，与分页器解耦（VC 双向同步）。
@MainActor
final class TiebaForumBoardsBarView: UIView {
  /// 点击某颗胶囊（用户主动切换）。
  var onSelect: ((Int) -> Void)?

  private(set) var selectedIndex = 0
  private var titles: [String] = []
  private var chipColor: UIColor = .secondarySystemFill
  private var onChipColor: UIColor = .label

  private let glassBackground = UIVisualEffectView(effect: nil)
  private lazy var collectionView: UICollectionView = {
    let layout = UICollectionViewFlowLayout()
    layout.scrollDirection = .horizontal
    layout.minimumLineSpacing = 8
    layout.minimumInteritemSpacing = 8
    layout.sectionInset = UIEdgeInsets(top: 6, left: 12, bottom: 6, right: 12)
    let view = UICollectionView(frame: .zero, collectionViewLayout: layout)
    view.backgroundColor = .clear
    view.showsHorizontalScrollIndicator = false
    view.alwaysBounceHorizontal = true
    view.contentInsetAdjustmentBehavior = .never
    view.register(
      TiebaForumBoardPillCell.self,
      forCellWithReuseIdentifier: TiebaForumBoardPillCell.reuseIdentifier
    )
    view.dataSource = self
    view.delegate = self
    return view
  }()

  override init(frame: CGRect) {
    super.init(frame: frame)
    backgroundColor = .clear
    isOpaque = false

    glassBackground.translatesAutoresizingMaskIntoConstraints = false
    glassBackground.layer.cornerRadius = TiebaForumBoardsBarView.barHeight / 2
    glassBackground.layer.cornerCurve = .continuous
    glassBackground.clipsToBounds = true
    addSubview(glassBackground)

    collectionView.translatesAutoresizingMaskIntoConstraints = false
    glassBackground.contentView.addSubview(collectionView)

    NSLayoutConstraint.activate([
      glassBackground.leadingAnchor.constraint(equalTo: leadingAnchor),
      glassBackground.trailingAnchor.constraint(equalTo: trailingAnchor),
      glassBackground.topAnchor.constraint(equalTo: topAnchor),
      glassBackground.bottomAnchor.constraint(equalTo: bottomAnchor),
      collectionView.leadingAnchor.constraint(equalTo: glassBackground.contentView.leadingAnchor),
      collectionView.trailingAnchor.constraint(equalTo: glassBackground.contentView.trailingAnchor),
      collectionView.topAnchor.constraint(equalTo: glassBackground.contentView.topAnchor),
      collectionView.bottomAnchor.constraint(equalTo: glassBackground.contentView.bottomAnchor),
    ])

    configureGlass()
  }

  @available(*, unavailable)
  required init?(coder: NSCoder) {
    fatalError("init(coder:) has not been implemented")
  }

  /// 吸顶栏高度（含上下留白）。JXPagingView 的 pin header 高度由 VC 返回同一常量。
  static let barHeight: CGFloat = 48
  /// 胶囊高度。
  private static let pillHeight: CGFloat = 34

  override var intrinsicContentSize: CGSize {
    CGSize(width: UIView.noIntrinsicMetric, height: Self.barHeight)
  }

  // MARK: - 对外 API

  /// 更新板块标题（不改变选中态）。
  func setBoards(_ titles: [String]) {
    self.titles = titles
    if selectedIndex >= titles.count { selectedIndex = max(0, titles.count - 1) }
    collectionView.reloadData()
    scrollToSelected(animated: false)
  }

  /// 外部（分页器）同步选中态：只更新 UI，不回调 onSelect。
  func setSelected(_ index: Int, animated: Bool) {
    guard titles.indices.contains(index) else { return }
    let changed = index != selectedIndex
    selectedIndex = index
    collectionView.reloadData()
    scrollToSelected(animated: animated && changed)
  }

  /// 主题色（chip 背景 / 文字色），由 VC 从页面 palette 传入。
  func applyColors(chip: UIColor, onChip: UIColor) {
    chipColor = chip
    onChipColor = onChip
    collectionView.reloadData()
  }

  private func scrollToSelected(animated: Bool) {
    guard titles.indices.contains(selectedIndex) else { return }
    collectionView.layoutIfNeeded()
    collectionView.scrollToItem(
      at: IndexPath(item: selectedIndex, section: 0),
      at: .centeredHorizontally,
      animated: animated
    )
  }

  // MARK: - 玻璃

  private func configureGlass() {
    if #available(iOS 26.0, *) {
      let container = UIGlassContainerEffect()
      container.spacing = 8
      glassBackground.effect = container
      glassBackground.contentView.backgroundColor = .clear
    } else {
      glassBackground.effect = UIBlurEffect(style: .systemUltraThinMaterial)
    }
    glassBackground.layer.borderWidth = 0.5
    glassBackground.layer.borderColor = UIColor.separator.withAlphaComponent(0.35).cgColor
  }
}

// MARK: - UICollectionViewDataSource / Delegate

extension TiebaForumBoardsBarView: UICollectionViewDataSource, UICollectionViewDelegate {
  func collectionView(_ collectionView: UICollectionView, numberOfItemsInSection section: Int) -> Int {
    titles.count
  }

  func collectionView(
    _ collectionView: UICollectionView,
    cellForItemAt indexPath: IndexPath
  ) -> UICollectionViewCell {
    let cell = collectionView.dequeueReusableCell(
      withReuseIdentifier: TiebaForumBoardPillCell.reuseIdentifier,
      for: indexPath
    )
    guard let pill = cell as? TiebaForumBoardPillCell else { return cell }
    pill.configure(
      title: titles[indexPath.item],
      isSelected: indexPath.item == selectedIndex,
      chip: chipColor,
      onChip: onChipColor
    )
    return pill
  }

  func collectionView(_ collectionView: UICollectionView, didSelectItemAt indexPath: IndexPath) {
    guard indexPath.item != selectedIndex else { return }
    setSelected(indexPath.item, animated: true)
    onSelect?(indexPath.item)
  }
}

extension TiebaForumBoardsBarView: UICollectionViewDelegateFlowLayout {
  func collectionView(
    _ collectionView: UICollectionView,
    layout collectionViewLayout: UICollectionViewLayout,
    sizeForItemAt indexPath: IndexPath
  ) -> CGSize {
    let font = TiebaForumBoardPillCell.measureFont
    let text = titles[indexPath.item] as NSString
    let width = ceil(text.size(withAttributes: [.font: font]).width) + 28
    return CGSize(width: width, height: Self.pillHeight)
  }
}

// MARK: - 胶囊 Cell

@MainActor
final class TiebaForumBoardPillCell: UICollectionViewCell {
  static let reuseIdentifier = "TiebaForumBoardPillCell"
  static let measureFont = UIFont.systemFont(ofSize: 14, weight: .medium)

  private let glassView = UIVisualEffectView(effect: nil)
  private let titleLabel = UILabel()

  override init(frame: CGRect) {
    super.init(frame: frame)
    backgroundColor = .clear
    contentView.backgroundColor = .clear

    glassView.translatesAutoresizingMaskIntoConstraints = false
    glassView.layer.cornerRadius = 17
    glassView.layer.cornerCurve = .continuous
    glassView.clipsToBounds = true
    contentView.addSubview(glassView)

    titleLabel.translatesAutoresizingMaskIntoConstraints = false
    titleLabel.font = Self.measureFont
    titleLabel.textAlignment = .center
    contentView.addSubview(titleLabel)

    NSLayoutConstraint.activate([
      glassView.leadingAnchor.constraint(equalTo: contentView.leadingAnchor),
      glassView.trailingAnchor.constraint(equalTo: contentView.trailingAnchor),
      glassView.topAnchor.constraint(equalTo: contentView.topAnchor),
      glassView.bottomAnchor.constraint(equalTo: contentView.bottomAnchor),
      titleLabel.centerXAnchor.constraint(equalTo: contentView.centerXAnchor),
      titleLabel.centerYAnchor.constraint(equalTo: contentView.centerYAnchor),
    ])
  }

  @available(*, unavailable)
  required init?(coder: NSCoder) {
    fatalError("init(coder:) has not been implemented")
  }

  func configure(title: String, isSelected: Bool, chip: UIColor, onChip: UIColor) {
    titleLabel.text = title
    titleLabel.textColor = isSelected ? onChip : onChip.withAlphaComponent(0.62)
    titleLabel.font = isSelected
      ? UIFont.systemFont(ofSize: 14, weight: .semibold)
      : Self.measureFont

    if #available(iOS 26.0, *) {
      let glass = UIGlassEffect(style: .regular)
      glass.isInteractive = false
      glass.tintColor = isSelected ? chip.withAlphaComponent(0.9) : nil
      glassView.effect = glass
      glassView.backgroundColor = .clear
    } else {
      glassView.effect = nil
      glassView.backgroundColor = isSelected ? chip : .clear
    }
    glassView.layer.borderWidth = isSelected ? 0.5 : 0
    glassView.layer.borderColor = isSelected
      ? onChip.withAlphaComponent(0.18).cgColor
      : UIColor.clear.cgColor
  }
}
