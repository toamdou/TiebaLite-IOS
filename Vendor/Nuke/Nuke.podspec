Pod::Spec.new do |s|
  s.name             = 'Nuke'
  s.version          = '14.0.2'
  s.summary          = 'Image loading system'
  s.description      = <<-DESC
vendor 的 Nuke 14.0.2 源码（来源 tag 14.0.2，MIT，见同目录 LICENSE）。

⚠️ 本仓库的 CocoaPods 构建路径已退役，实际构建统一走 Bazel（根 BUILD.bazel /
Vendor/Nuke/BUILD.bazel）；此 podspec 仅保留随 vendor 的版本元数据。Bazel 侧是三个独立
Swift module：Nuke / NukeUI / NukeExtensions（NukeUI 依赖 Nuke，NukeExtensions 依赖
NukeUI 与 Nuke；本文件拆出 UI subspec 仅用于记录源码归属）。

Nuke 14 要求 Xcode 27+ / Swift 6.4 / iOS 16+（本 App 最低 iOS 17），源码按 Swift 6
语言模式编译。上游包内带 no-op PrivacyInfo.xcprivacy，Bazel 不把它嵌进 app bundle
（避免与本 App 自己的隐私清单冲突）。
  DESC
  s.homepage         = 'https://github.com/kean/Nuke'
  s.license          = { :type => 'MIT', :file => 'LICENSE' }
  s.author           = { 'Alexander Grebenyuk' => 'https://github.com/kean' }
  s.platform         = :ios, '16.0'
  s.source           = { :path => '.' }

  s.subspec 'Core' do |c|
    c.source_files = 'Sources/Nuke/**/*.swift'
  end

  s.subspec 'UI' do |u|
    u.source_files = 'Sources/NukeUI/**/*.swift'
    u.dependency 'Nuke/Core'
  end

  s.subspec 'Extensions' do |e|
    e.source_files = 'Sources/NukeExtensions/**/*.swift'
    e.dependency 'Nuke/Core'
    e.dependency 'Nuke/UI'
  end

  s.default_subspec = 'Core'
  # Swift 6 语言模式：Nuke 14 的 actor 隔离检查需要它。
  s.swift_versions = ['6.0']
end
