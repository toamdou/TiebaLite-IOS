// TiebaUrlWhitelist —— URL 白名单（哪些链接可以应用内打开）。
//
// 移植自上游 submodules/UrlWhitelist/Sources/UrlWhitelist.swift。
// 本仓改名：isConcealedUrlWhitelisted → tiebaIsConcealedUrlWhitelisted、parseUrl → tiebaParseUrl —— 公开符号加本仓前缀，避免污染模块全局命名空间
// 本仓改动：
//   1) 白名单域名换成百度系 —— 上游那份是它自家域名，在贴吧里恒不命中，等于白名单失效。
//   2) 删掉上游"官网域名 + /blog/ /tour/ 原生路径"那段分支：那是它自家官网路径，
//      对 tieba.baidu.com 无意义；百度系域名靠下面的域名集合命中即可。
//   3) 删掉上游 "tg://premium_*" 分支：那是上游自家深层链接协议，贴吧不存在这个词法。
//   4) 安全审计 S2：删掉 tel: 的"免伪装确认"直通（电话链接与其它 scheme 同样参与
//      伪装检测），并新增非 http(s) scheme 的外开判定 tiebaExternalSchemeVerdict。
// 其余（同形字检测 hasLatin && hasNonLatin）逐行未改。

import Foundation

private let whitelistedHosts: Set<String> = Set([
    "baidu.com",
    "tieba.baidu.com",
    "pan.baidu.com",
    "tieba.com"
])

public func tiebaIsConcealedUrlWhitelisted(_ url: URL) -> Bool {
    if var host = url.host?.lowercased() {
        let www = "www."
        if host.hasPrefix(www) {
            host.removeFirst(www.count)
        }
        if whitelistedHosts.contains(host) {
            return true
        }
    }
    return false
}

public func tiebaParseUrl(url: String, wasConcealed: Bool) -> (string: String, concealed: Bool) {
    var parsedUrlValue: URL?
    if url.lowercased().hasPrefix("http://") || url.lowercased().hasPrefix("https://"), let parsed = URL(string: url) {
        parsedUrlValue = parsed
    } else if let parsed = URL(string: "https://" + url) {
        parsedUrlValue = parsed
    } else if let encoded = url.addingPercentEncoding(withAllowedCharacters: .urlQueryAllowed) {
        // 已带 scheme（如 https://…/中文 在上一支解析失败）不能再补 https://；
        // 裸域名（tieba.baidu.com/中文）必须补上，否则 host 为 nil、中文路径会被
        // 误算进 host 触发同形字伪装判定。
        let candidate = encoded.range(of: "://") == nil ? "https://" + encoded : encoded
        parsedUrlValue = URL(string: candidate)
    }
    let host = parsedUrlValue?.host ?? url
    
    let rawHost = (host as NSString).removingPercentEncoding ?? host
    var latin = CharacterSet()
    latin.insert(charactersIn: "A"..."Z")
    latin.insert(charactersIn: "a"..."z")
    latin.insert(charactersIn: "0"..."9")
    var punctuation = CharacterSet()
    punctuation.insert(charactersIn: ".-/+_?=")
    var hasLatin = false
    var hasNonLatin = false
    for c in rawHost {
        if c.unicodeScalars.allSatisfy(punctuation.contains) {
        } else if c.unicodeScalars.allSatisfy(latin.contains) {
            hasLatin = true
        } else {
            hasNonLatin = true
        }
    }
    var concealed = wasConcealed
    if hasLatin && hasNonLatin {
        concealed = true
    }
    
    var rawDisplayUrl: String
    if hasNonLatin {
        rawDisplayUrl = url.addingPercentEncoding(withAllowedCharacters: .urlQueryAllowed) ?? url
    } else {
        rawDisplayUrl = url
    }
    
    if let parsedUrlValue = parsedUrlValue, tiebaIsConcealedUrlWhitelisted(parsedUrlValue) {
        concealed = false
    }
    
    return (rawDisplayUrl, concealed)
}

// MARK: - 非 http(s) 外开策略（安全审计 S2）
//
// WebView 与帖子正文里的自定义 scheme 不能无条件交给 `UIApplication.shared.open`：
// 页面内容（帖子可含任意链接）借此能静默唤起任意 App 或系统动作（拨号、短信、
// 商店、快捷指令……）。这里把 scheme 显式分三档，未列出的 scheme 一律拒绝——
// 安全默认拒绝，宁可"点了没反应"也不静默唤起：
//   - .open：百度系自家 App 深链，页面正常引导路径，直接打开；
//   - .confirm：系统动作与常见三方 App 深链，先弹确认框展示真实 URL，用户点
//     「打开」才唤起（旧实现对这类链接直接打开、无确认）；
//   - .deny：javascript:/data:/file:/about: 等伪协议与未列出的 scheme。
//
// 判定本身是纯函数，WebView 主线程与 TiebaLinkOpener 共用。

/// 非 http(s) URL 的外开档位。
public enum TiebaExternalSchemeVerdict: Equatable, Sendable {
    /// 直接打开（百度系自家 App 深链）。
    case open
    /// 先弹确认框，用户确认后才打开。
    case confirm
    /// 不打开。
    case deny
}

/// 直接打开：百度系自家 App 深链。com.baidu.tieba 也注册在本应用（会回到本应用
/// 的深链入口，再走一遍 TiebaNavigator 校验）。
private let tiebaTrustedExternalSchemes: Set<String> = [
    "tieba",
    "com.baidu.tieba",
    "baiduboxapp",
]

/// 需确认后打开：系统动作（电话/邮件）与常见三方 App（视频/社交/购物/支付）。
private let tiebaConfirmedExternalSchemes: Set<String> = [
    "tel",
    "mailto",
    "bilibili",
    "weixin",
    "alipay",
    "taobao",
    "openapp.jdmobile",
    "sinaweibo",
    "zhihu",
    "snssdk1128",
]

/// 非 http(s) URL 的外开判定（安全审计 S2）。
public func tiebaExternalSchemeVerdict(_ url: URL) -> TiebaExternalSchemeVerdict {
    guard let scheme = url.scheme?.lowercased(), !scheme.isEmpty else { return .deny }
    if tiebaTrustedExternalSchemes.contains(scheme) {
        return .open
    }
    if tiebaConfirmedExternalSchemes.contains(scheme) {
        return .confirm
    }
    return .deny
}

// MARK: - 共享 Cookie 域（安全审计 S3）

/// 共享 Cookie 回写允许的域：只放行百度系。
///
/// WebView 里的第三方资源（广告/统计/iframe）同样会触发 cookie 变化；把它们全量
/// 搬进进程级 `HTTPCookieStorage`，之后所有 WebView/URLSession 都能看到第三方
/// cookie（隐私泄漏 + 跨站点串味）。登录页把共享 cookie 灌进 WK 时同理，只灌
/// 百度系，避免往通行证页上下文注入无关 cookie。
public func tiebaIsSharedCookieDomain(_ cookie: HTTPCookie) -> Bool {
    let domain = cookie.domain.lowercased()
        .trimmingCharacters(in: CharacterSet(charactersIn: "."))
    return domain == "baidu.com" || domain.hasSuffix(".baidu.com")
}
