import SwiftUI

enum DemoKind: String, CaseIterable, Identifiable {
    case partner, move, resize, grid, snap, shake, fill, divider, linked, swap
    case restore, layout, switcher, focus, overview, pair, close, visuals

    var id: String { rawValue }

    var title: String {
        switch self {
        case .partner: L10n.text("gestures.film.partner.title")
        case .move: L10n.text("gestures.film.move.title")
        case .resize: L10n.text("gestures.film.resize.title")
        case .grid: L10n.text("gestures.film.grid.title")
        case .snap: L10n.text("gestures.film.snap.title")
        case .shake: L10n.text("gestures.film.shake.title")
        case .fill: L10n.text("gestures.film.fill.title")
        case .divider: L10n.text("gestures.film.divider.title")
        case .linked: L10n.text("gestures.film.linked.title")
        case .swap: L10n.text("gestures.film.swap.title")
        case .restore: L10n.text("gestures.film.restore.title")
        case .layout: L10n.text("gestures.film.layout.title")
        case .switcher: L10n.text("gestures.film.switcher.title")
        case .focus: L10n.text("gestures.film.focus.title")
        case .overview: L10n.text("gestures.film.overview.title")
        case .pair: L10n.text("gestures.film.pair.title")
        case .close: L10n.text("gestures.film.close.title")
        case .visuals: L10n.text("gestures.film.visuals.title")
        }
    }

    var detail: String {
        switch self {
        case .partner: L10n.text("gestures.film.partner.detail")
        case .move: L10n.text("gestures.film.move.detail")
        case .resize: L10n.text("gestures.film.resize.detail")
        case .grid: L10n.text("gestures.film.grid.detail")
        case .snap: L10n.text("gestures.film.snap.detail")
        case .shake: L10n.text("gestures.film.shake.detail")
        case .fill: L10n.text("gestures.film.fill.detail")
        case .divider: L10n.text("gestures.film.divider.detail")
        case .linked: L10n.text("gestures.film.linked.detail")
        case .swap: L10n.text("gestures.film.swap.detail")
        case .restore: L10n.text("gestures.film.restore.detail")
        case .layout: L10n.text("gestures.film.layout.detail")
        case .switcher: L10n.text("gestures.film.switcher.detail")
        case .focus: L10n.text("gestures.film.focus.detail")
        case .overview: L10n.text("gestures.film.overview.detail")
        case .pair: L10n.text("gestures.film.pair.detail")
        case .close: L10n.text("gestures.film.close.detail")
        case .visuals: L10n.text("gestures.film.visuals.detail")
        }
    }

    var start: String {
        switch self {
        case .partner: L10n.text("gestures.film.partner.start")
        case .move: L10n.text("gestures.film.move.start")
        case .resize: L10n.text("gestures.film.resize.start")
        case .grid: L10n.text("gestures.film.grid.start")
        case .snap: L10n.text("gestures.film.snap.start")
        case .shake: L10n.text("gestures.film.shake.start")
        case .fill: L10n.text("gestures.film.fill.start")
        case .divider: L10n.text("gestures.film.divider.start")
        case .linked: L10n.text("gestures.film.linked.start")
        case .swap: L10n.text("gestures.film.swap.start")
        case .restore: L10n.text("gestures.film.restore.start")
        case .layout: L10n.text("gestures.film.layout.start")
        case .switcher: L10n.text("gestures.film.switcher.start")
        case .focus: L10n.text("gestures.film.focus.start")
        case .overview: L10n.text("gestures.film.overview.start")
        case .pair: L10n.text("gestures.film.pair.start")
        case .close: L10n.text("gestures.film.close.start")
        case .visuals: L10n.text("gestures.film.visuals.start")
        }
    }

    var action: String {
        switch self {
        case .partner: L10n.text("gestures.film.partner.action")
        case .move: L10n.text("gestures.film.move.action")
        case .resize: L10n.text("gestures.film.resize.action")
        case .grid: L10n.text("gestures.film.grid.action")
        case .snap: L10n.text("gestures.film.snap.action")
        case .shake: L10n.text("gestures.film.shake.action")
        case .fill: L10n.text("gestures.film.fill.action")
        case .divider: L10n.text("gestures.film.divider.action")
        case .linked: L10n.text("gestures.film.linked.action")
        case .swap: L10n.text("gestures.film.swap.action")
        case .restore: L10n.text("gestures.film.restore.action")
        case .layout: L10n.text("gestures.film.layout.action")
        case .switcher: L10n.text("gestures.film.switcher.action")
        case .focus: L10n.text("gestures.film.focus.action")
        case .overview: L10n.text("gestures.film.overview.action")
        case .pair: L10n.text("gestures.film.pair.action")
        case .close: L10n.text("gestures.film.close.action")
        case .visuals: L10n.text("gestures.film.visuals.action")
        }
    }

    var finish: String {
        switch self {
        case .partner: L10n.text("gestures.film.partner.finish")
        case .move: L10n.text("gestures.film.move.finish")
        case .resize: L10n.text("gestures.film.resize.finish")
        case .grid: L10n.text("gestures.film.grid.finish")
        case .snap: L10n.text("gestures.film.snap.finish")
        case .shake: L10n.text("gestures.film.shake.finish")
        case .fill: L10n.text("gestures.film.fill.finish")
        case .divider: L10n.text("gestures.film.divider.finish")
        case .linked: L10n.text("gestures.film.linked.finish")
        case .swap: L10n.text("gestures.film.swap.finish")
        case .restore: L10n.text("gestures.film.restore.finish")
        case .layout: L10n.text("gestures.film.layout.finish")
        case .switcher: L10n.text("gestures.film.switcher.finish")
        case .focus: L10n.text("gestures.film.focus.finish")
        case .overview: L10n.text("gestures.film.overview.finish")
        case .pair: L10n.text("gestures.film.pair.finish")
        case .close: L10n.text("gestures.film.close.finish")
        case .visuals: L10n.text("gestures.film.visuals.finish")
        }
    }
}
