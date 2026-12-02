import SwiftUI
import UserNotifications
import BackgroundTasks

@main
struct YamtrackApp: App {
    @UIApplicationDelegateAdaptor(AppDelegate.self) private var appDelegate
    @Environment(\.scenePhase) private var scenePhase
    @State private var model = AppModel.shared

    var body: some Scene {
        WindowGroup {
            RootView()
                .environment(model)
                .environment(NotificationPreferences.shared)
                .environment(NotificationScheduler.shared)
                .onOpenURL { model.handle(url: $0) }
                #if DEBUG
                .task { await model.debugAutoSignIn() }
                #endif
        }
        .onChange(of: scenePhase) { _, phase in
            switch phase {
            case .active:
                Task {
                    await model.refreshUser()
                    await NotificationScheduler.shared.refresh(reason: "foreground")
                }
            case .background:
                NotificationScheduler.scheduleBackgroundRefresh()
            default:
                break
            }
        }
        .backgroundTask(.appRefresh(NotificationScheduler.refreshTaskID)) {
            // Keep the exact-time alert schedule fresh even if the app isn't opened.
            NotificationScheduler.scheduleBackgroundRefresh()
            await NotificationScheduler.shared.refresh(reason: "background")
        }
    }
}

final class AppDelegate: NSObject, UIApplicationDelegate, UNUserNotificationCenterDelegate {
    func application(_ application: UIApplication,
                     didFinishLaunchingWithOptions launchOptions: [UIApplication.LaunchOptionsKey: Any]? = nil) -> Bool {
        UNUserNotificationCenter.current().delegate = self
        Task { @MainActor in NotificationScheduler.shared.registerCategories() }
        return true
    }

    // Show alerts even while the app is open.
    func userNotificationCenter(_ center: UNUserNotificationCenter, willPresent notification: UNNotification) async
        -> UNNotificationPresentationOptions {
        Task { @MainActor in AppModel.shared.didMutate() }
        return [.banner, .list, .sound]
    }

    func userNotificationCenter(_ center: UNUserNotificationCenter, didReceive response: UNNotificationResponse) async {
        let info = response.notification.request.content.userInfo
        switch response.actionIdentifier {
        case NotificationScheduler.actionMarkWatched:
            await NotificationScheduler.shared.handleMarkWatched(userInfo: info)
        case NotificationScheduler.actionMute:
            await NotificationScheduler.shared.handleMute(userInfo: info)
        case UNNotificationDefaultActionIdentifier:
            await MainActor.run { Self.openDetail(from: info) }
        default:
            break
        }
    }

    @MainActor
    private static func openDetail(from info: [AnyHashable: Any]) {
        guard let source = info["source"] as? String,
              let typeRaw = info["media_type"] as? String,
              let type = MediaType(rawValue: typeRaw),
              let mediaId = info["media_id"] as? String else { return }
        let ref = MediaRef(source: source, mediaType: type, mediaId: mediaId, title: info["title"] as? String)
        let model = AppModel.shared
        model.popToRoot(.home)
        if type == .tv, let season = info["season_number"] as? Int,
           let episode = info["episode_number"] as? Int, (info["episode_count"] as? Int ?? 1) == 1 {
            model.open(.episode(ref, season: season, episode: episode), in: .home)
        } else if type == .tv, let season = info["season_number"] as? Int {
            model.open(.season(ref, season), in: .home)
        } else {
            model.open(.media(ref), in: .home)
        }
    }
}
