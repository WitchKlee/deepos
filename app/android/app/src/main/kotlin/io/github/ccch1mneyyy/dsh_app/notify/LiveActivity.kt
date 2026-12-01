package io.github.ccch1mneyyy.dsh_app.notify

import android.annotation.SuppressLint
import android.app.Notification
import android.app.NotificationChannel
import android.app.NotificationManager
import android.app.PendingIntent
import android.content.Context
import android.content.Intent
import android.graphics.drawable.Icon
import android.os.Build
import android.os.Bundle
import android.os.Handler
import android.os.HandlerThread
import android.os.SystemClock
import android.provider.Settings
import io.github.ccch1mneyyy.dsh_app.MainActivity
import io.github.ccch1mneyyy.dsh_app.R
import io.github.ccch1mneyyy.dsh_app.i18n.AppStrings
import io.github.ccch1mneyyy.dsh_app.runtime.VendorSettings
import io.github.ccch1mneyyy.dsh_app.theme.ThemeAccent

/**
 * The live activity: one ongoing notification (channel [CHANNEL], id [ID]) while the agent works or
 * waits on the user, asking Android 16+ to promote it to a Live Update (or HyperOS Focus island).
 */
object LiveActivity {
    const val CHANNEL = "dsh-live"
    const val ID = 3083

    /** `Notification.EXTRA_REQUEST_PROMOTED_ONGOING` (SDK 36.1). */
    const val EXTRA_REQUEST_PROMOTED_ONGOING = "android.requestPromotedOngoing"

    private const val PREFS = "dsh_live"
    private const val K_ENABLED = "enabled"
    private const val MIN_GAP_MS = 600L
    private const val REFRESH_MS = 4 * 60_000L
    private const val TIMEOUT_MS = 10 * 60_000L
    private const val ENDING_TIMEOUT_MS = 15_000L
    private const val ISLAND_TTL_MS = 60_000L

    private val ISLAND_VENDORS = setOf(VendorSettings.XIAOMI, VendorSettings.OPPO, VendorSettings.HONOR)

    private val handler: Handler by lazy { Handler(HandlerThread("dsh-live").apply { start() }.looper) }

    @Volatile private var app: Context? = null
    @Volatile private var agent: LiveContent? = null

    private var shown: LiveContent? = null
    private var posted = true
    private var postedAt = 0L

    @Volatile private var island: Boolean? = null
    @Volatile private var islandAt = 0L
    @Volatile private var islandChecking = false
    @Volatile var islandListener: (() -> Unit)? = null

    private val applyNow = Runnable { apply() }
    private val repost = Runnable {
        shown = null
        apply()
    }

    fun update(context: Context, enabled: Boolean, packId: String?, agent: LiveContent?) {
        val ctx = attach(context)
        val prefs = ctx.getSharedPreferences(PREFS, Context.MODE_PRIVATE)
        if (prefs.getBoolean(K_ENABLED, true) != enabled) prefs.edit().putBoolean(K_ENABLED, enabled).apply()
        this.agent = agent
        refresh(ctx)
    }

    fun refresh(context: Context) {
        attach(context)
        handler.removeCallbacks(applyNow)
        val wait = (postedAt + MIN_GAP_MS - SystemClock.elapsedRealtime()).coerceAtLeast(0)
        handler.postDelayed(applyNow, wait)
    }

    fun status(context: Context): Map<String, Any?> {
        val ctx = attach(context)
        val canPost = canPromote(ctx)
        val page = Build.VERSION.SDK_INT >= Build.VERSION_CODES.BAKLAVA &&
            settingsIntent(ctx).resolveActivity(ctx.packageManager) != null
        val xiaomi = XiaomiFocus.allowed(ctx)
        return mapOf(
            "supported" to (canPost || page || xiaomi),
            "allowed" to (canPost || xiaomi),
            "settings" to page,
            "xiaomiFocus" to xiaomi,
            "sdk" to Build.VERSION.SDK_INT,
        )
    }

    fun islandShows(context: Context): Boolean {
        val ctx = attach(context)
        if ((island == null || SystemClock.elapsedRealtime() - islandAt > ISLAND_TTL_MS) && !islandChecking) {
            islandChecking = true
            handler.post { checkIsland(ctx) }
        }
        return island == true
    }

    fun islandSupport(context: Context): Map<String, Any?> {
        val ctx = attach(context)
        return mapOf("vendor" to (islandVendor() || XiaomiFocus.allowed(ctx)), "shows" to checkIsland(ctx))
    }

    private fun islandVendor(): Boolean = VendorSettings.vendorOf(Build.MANUFACTURER, Build.BRAND) in ISLAND_VENDORS

    private fun checkIsland(ctx: Context): Boolean {
        val shows = enabled(ctx) && posts(ctx) && (XiaomiFocus.allowed(ctx) || (islandVendor() && canPromote(ctx)))
        islandAt = SystemClock.elapsedRealtime()
        islandChecking = false
        if (island != shows) {
            island = shows
            islandListener?.invoke()
        }
        return shows
    }

    @SuppressLint("InlinedApi")
    fun settingsIntent(context: Context): Intent =
        Intent(Settings.ACTION_APP_NOTIFICATION_PROMOTION_SETTINGS).putExtra(Settings.EXTRA_APP_PACKAGE, context.packageName)

    private fun attach(context: Context): Context = context.applicationContext.also { app = it }

    private fun enabled(ctx: Context) = ctx.getSharedPreferences(PREFS, Context.MODE_PRIVATE).getBoolean(K_ENABLED, true)

    private fun canPromote(ctx: Context): Boolean = Build.VERSION.SDK_INT >= Build.VERSION_CODES.BAKLAVA &&
        runCatching { nm(ctx).canPostPromotedNotifications() }.getOrDefault(false)

    private fun nm(ctx: Context) = ctx.getSystemService(Context.NOTIFICATION_SERVICE) as NotificationManager

    private fun posts(ctx: Context): Boolean = runCatching {
        val nm = nm(ctx)
        nm.areNotificationsEnabled() &&
            (nm.getNotificationChannel(CHANNEL)?.importance ?: NotificationManager.IMPORTANCE_DEFAULT) > NotificationManager.IMPORTANCE_MIN
    }.getOrDefault(false)

    private fun apply() {
        val ctx = app ?: return
        checkIsland(ctx)
        val content = if (enabled(ctx) && (canPromote(ctx) || XiaomiFocus.allowed(ctx))) agent else null
        if (content == null) {
            handler.removeCallbacks(repost)
            if (posted) nm(ctx).cancel(ID)
            posted = false
            shown = null
            return
        }
        if (content == shown) return
        runCatching { post(ctx, content) }.onFailure { return }
        posted = true
        shown = content
        postedAt = SystemClock.elapsedRealtime()
        handler.removeCallbacks(repost)
        if (!content.ending) handler.postDelayed(repost, REFRESH_MS)
    }

    private fun post(ctx: Context, c: LiveContent) {
        val nm = nm(ctx)
        ensureChannel(ctx, nm)
        val color = ThemeAccent.notificationColor(ctx)
        val builder = Notification.Builder(ctx, CHANNEL)
            .setSmallIcon(R.drawable.ic_stat_dsh)
            .setColor(color)
            .setContentTitle(c.title)
            .setContentText(c.text.ifEmpty { null })
            .setOngoing(true)
            .setOnlyAlertOnce(true)
            .setCategory(if (c.busy) Notification.CATEGORY_PROGRESS else Notification.CATEGORY_STATUS)
            .setVisibility(Notification.VISIBILITY_PRIVATE)
            .setPublicVersion(publicVersion(ctx, c, color))
            .setContentIntent(openIntent(ctx, c))
            .setTimeoutAfter(if (c.ending) ENDING_TIMEOUT_MS else TIMEOUT_MS)
            .addExtras(Bundle().apply { putBoolean(EXTRA_REQUEST_PROMOTED_ONGOING, true) })
        val since = c.sinceMs
        if (since != null && !c.ending) builder.setWhen(since).setShowWhen(true).setUsesChronometer(true) else builder.setShowWhen(false)
        if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.BAKLAVA) {
            builder.setStyle(
                if (c.busy) {
                    Notification.ProgressStyle()
                        .setProgressSegments(listOf(Notification.ProgressStyle.Segment(1).setColor(color)))
                        .setProgressIndeterminate(true)
                } else {
                    Notification.BigTextStyle().bigText(c.text)
                },
            )
            c.chipWords?.let(builder::setShortCriticalText)
        } else if (c.busy) {
            builder.setProgress(0, 0, true)
        } else {
            builder.setStyle(Notification.BigTextStyle().bigText(c.text))
        }
        val icon = Icon.createWithResource(ctx, R.mipmap.ic_launcher)
        XiaomiFocus.apply(ctx, builder, c, icon)
        nm.notify(ID, builder.build())
    }

    private fun publicVersion(ctx: Context, c: LiveContent, color: Int): Notification {
        val builder = Notification.Builder(ctx, CHANNEL)
            .setSmallIcon(R.drawable.ic_stat_dsh)
            .setColor(color)
            .setContentTitle(AppStrings.APP_NAME)
            .setContentText(c.publicText)
            .setOngoing(true)
        if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.BAKLAVA) c.chipWords?.let(builder::setShortCriticalText)
        return builder.build()
    }

    private fun openIntent(ctx: Context, c: LiveContent): PendingIntent {
        val session = c.sessionId
        val host = c.host
        if (session != null && host != null) return ChatNotifier(ctx).sessionIntent(session, host, "live", c.eventId, ID)
        return PendingIntent.getActivity(
            ctx, ID, Intent(ctx, MainActivity::class.java).addFlags(Intent.FLAG_ACTIVITY_SINGLE_TOP),
            PendingIntent.FLAG_IMMUTABLE or PendingIntent.FLAG_UPDATE_CURRENT,
        )
    }

    private fun ensureChannel(ctx: Context, nm: NotificationManager) {
        if (nm.getNotificationChannel(CHANNEL) != null) return
        nm.createNotificationChannel(
            NotificationChannel(CHANNEL, AppStrings.get(ctx, R.string.live_channel), NotificationManager.IMPORTANCE_DEFAULT).apply {
                description = AppStrings.get(ctx, R.string.live_channel_description)
                setSound(null, null)
                enableVibration(false)
                setShowBadge(false)
                lockscreenVisibility = Notification.VISIBILITY_PRIVATE
            },
        )
    }
}
