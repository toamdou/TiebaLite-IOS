extension TiebaChrome {
  // 系统导航项自行处理按压。业务反馈由确认操作的页面按用户场景偏好触发。
  static func setHapticChromeHapticsEnabled(_ enabled: Bool) { TiebaHaptics.setEnabled(enabled) }
}
