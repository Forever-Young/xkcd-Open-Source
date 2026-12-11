import FirebaseCore
import FirebaseMessaging
import SwiftUI
import UserNotifications

@MainActor
final class ComicNotifications: NSObject, ObservableObject {
    static let shared = ComicNotifications()

    @Published private(set) var enabled = UserDefaults.standard.bool(forKey: "comicAlertsEnabled")
    @Published private(set) var status = ""
    @Published var openedComic: Int?

    private let defaults = UserDefaults.standard
    private let topic = Bundle.main.object(forInfoDictionaryKey: "XKCDNotificationTopic") as? String ?? "xkcd-new-comics"
    private let cleanupKey = "comicAlertsCleanupPending"
    private let onboardingKey = "comicAlertsOnboardingOffered"
    private var subscriptionKey: String { "comicAlertsSubscription.\(topic)" }
    private var changingSubscription = false
    private var registration: String?
    private var requestingAPNs = false

    var isConfigured: Bool { Bundle.main.url(forResource: "GoogleService-Info", withExtension: "plist") != nil }

    func shouldOfferOnboarding() async -> Bool {
        guard isConfigured, !enabled, !defaults.bool(forKey: onboardingKey) else { return false }
        let settings = await UNUserNotificationCenter.current().notificationSettings()
        guard !Task.isCancelled, settings.authorizationStatus == .notDetermined,
              !enabled, !defaults.bool(forKey: onboardingKey) else { return false }
        defaults.set(true, forKey: onboardingKey)
        return true
    }

    func setEnabled(_ value: Bool) async {
        defaults.set(true, forKey: onboardingKey)
        enabled = value
        defaults.set(value, forKey: "comicAlertsEnabled")
        status = ""
        if value {
            do {
                _ = try await UNUserNotificationCenter.current().requestAuthorization(options: [.alert, .sound])
            } catch {
                status = "Couldn’t ask for notification permission."
                return
            }
        }
        await reconcilePermission()
    }

    func reconcilePermission() async {
        guard isConfigured else { return }
        guard enabled else {
            await removeSubscription()
            return
        }

        let settings = await UNUserNotificationCenter.current().notificationSettings()
        guard enabled else { return }
        switch settings.authorizationStatus {
        case .authorized, .provisional, .ephemeral:
            configureMessaging()
            guard !requestingAPNs else { return }
            if registration != nil {
                await subscribeIfNeeded()
            } else {
                requestingAPNs = true
                status = "Registering for notifications…"
                UIApplication.shared.registerForRemoteNotifications()
            }
        default:
            await removeSubscription()
            status = "Allow notifications in iOS Settings."
        }
    }

    private func configureMessaging() {
        if FirebaseApp.app() == nil { FirebaseApp.configure() }
        Messaging.messaging().delegate = self
        Messaging.messaging().isAutoInitEnabled = false
    }

    func receivedAPNsToken(_ token: Data) {
        requestingAPNs = false
        guard enabled, FirebaseApp.app() != nil else { return }
        defaults.set(true, forKey: cleanupKey)
        Messaging.messaging().apnsToken = token
        Messaging.messaging().register { error in
            if error != nil {
                Task { @MainActor in
                    self.status = "Couldn’t register. The app will retry when reopened."
                }
            }
        }
    }

    func apnsRegistrationFailed() {
        requestingAPNs = false
        if enabled { status = "Couldn’t register with Apple. The app will retry when reopened." }
    }

    private func subscribeIfNeeded() async {
        guard enabled, !changingSubscription, let registration else { return }
        if defaults.string(forKey: subscriptionKey) == registration {
            status = "New comic alerts are on."
            return
        }
        changingSubscription = true
        do {
            try await Messaging.messaging().subscribe(toTopic: topic)
            defaults.set(registration, forKey: subscriptionKey)
            status = "New comic alerts are on."
        } catch {
            status = "Couldn’t subscribe. The app will retry when reopened."
        }
        changingSubscription = false
        if !enabled {
            await removeSubscription()
        } else if self.registration != registration {
            await subscribeIfNeeded()
        }
    }

    private func removeSubscription() async {
        guard defaults.bool(forKey: cleanupKey), !changingSubscription else { return }
        changingSubscription = true
        configureMessaging()
        do {
            // Unregistering the installation removes its ability to receive FCM messages.
            try await Messaging.messaging().unregister()
            defaults.removeObject(forKey: subscriptionKey)
            defaults.removeObject(forKey: cleanupKey)
            registration = nil
            UIApplication.shared.unregisterForRemoteNotifications()
            status = ""
        } catch {
            status = "Alerts are off here. Firebase removal will retry when reopened."
        }
        changingSubscription = false
    }
}

extension ComicNotifications: MessagingDelegate {
    nonisolated func messaging(_ messaging: Messaging, didReceiveRegistration installationId: String?) {
        guard let installationId else { return }
        Task { @MainActor in
            guard self.enabled else { return }
            self.registration = installationId
            await self.subscribeIfNeeded()
        }
    }
}

final class ComicNotificationDelegate: NSObject, UIApplicationDelegate, UNUserNotificationCenterDelegate {
    func application(_ application: UIApplication, didFinishLaunchingWithOptions options: [UIApplication.LaunchOptionsKey: Any]? = nil) -> Bool {
        UNUserNotificationCenter.current().delegate = self
        return true
    }

    func application(_ application: UIApplication, didRegisterForRemoteNotificationsWithDeviceToken token: Data) {
        ComicNotifications.shared.receivedAPNsToken(token)
    }

    func application(_ application: UIApplication, didFailToRegisterForRemoteNotificationsWithError error: any Error) {
        ComicNotifications.shared.apnsRegistrationFailed()
    }

    nonisolated func userNotificationCenter(_ center: UNUserNotificationCenter, willPresent notification: UNNotification) async -> UNNotificationPresentationOptions {
        await MainActor.run { ComicNotifications.shared.enabled ? [.banner, .sound] : [] }
    }

    nonisolated func userNotificationCenter(_ center: UNUserNotificationCenter, didReceive response: UNNotificationResponse) async {
        guard let value = response.notification.request.content.userInfo["comic_number"] as? String,
              let number = Int(value), (1...100_000).contains(number) else { return }
        await MainActor.run { ComicNotifications.shared.openedComic = number }
    }
}
