package site.lynkco.xboxpad.z10.ui

import android.content.Context
import android.graphics.Color
import android.graphics.Typeface
import android.util.TypedValue
import android.view.Gravity
import android.view.View
import android.widget.FrameLayout
import android.widget.LinearLayout
import android.widget.TextView
import site.lynkco.xboxpad.z10.services.DrivingRestrictionGuard

/**
 * Full-screen opaque driving safety shield shown whenever Settings.Global.car_restriction_state >= 2.
 * Consumes all touch input while preserving WebRTC stream session in the background.
 */
class DrivingGuardOverlayView(context: Context) : FrameLayout(context) {
    private val stateBadge: TextView
    private val detailText: TextView

    init {
        setBackgroundColor(Color.parseColor("#F5060A0E"))
        isClickable = true
        isFocusable = true
        visibility = View.GONE

        val card = LinearLayout(context).apply {
            orientation = LinearLayout.VERTICAL
            gravity = Gravity.CENTER_HORIZONTAL
            background = makeCardDrawable(
                context,
                fillColor = UiColors.BG_SURFACE,
                borderColor = Color.parseColor("#5F232A"),
                radiusDp = 20,
                strokeDp = 1
            )
            setPadding(context.dp(48), context.dp(36), context.dp(48), context.dp(36))
        }

        stateBadge = makePillBadge(
            context,
            "行车安全护栏已启动",
            Color.parseColor("#FCA5A5"),
            UiColors.RED_SOFT,
            Color.parseColor("#7F1D1D")
        )
        card.addView(stateBadge, LinearLayout.LayoutParams(
            LinearLayout.LayoutParams.WRAP_CONTENT,
            LinearLayout.LayoutParams.WRAP_CONTENT
        ))

        val title = TextView(context).apply {
            text = "行车过程中已自动暂停画面与操控"
            setTextColor(UiColors.TEXT_PRIMARY)
            setTextSize(TypedValue.COMPLEX_UNIT_SP, 28f)
            typeface = Typeface.create("sans-serif-medium", Typeface.BOLD)
            gravity = Gravity.CENTER
        }
        card.addView(title, LinearLayout.LayoutParams(
            LinearLayout.LayoutParams.WRAP_CONTENT,
            LinearLayout.LayoutParams.WRAP_CONTENT
        ).apply { topMargin = context.dp(20) })

        detailText = TextView(context).apply {
            text = "当前车辆已离开 P 挡，触控、物理手柄与串流音频已安全静音锁定。WebRTC 连接保持在线，挂回 P 挡后自动恢复画面与操控。"
            setTextColor(UiColors.TEXT_SECONDARY)
            setTextSize(TypedValue.COMPLEX_UNIT_SP, 16f)
            gravity = Gravity.CENTER
            setLineSpacing(context.dpF(4f), 1.0f)
        }
        card.addView(detailText, LinearLayout.LayoutParams(
            context.dp(640),
            LinearLayout.LayoutParams.WRAP_CONTENT
        ).apply { topMargin = context.dp(14) })

        addView(card, LayoutParams(
            LayoutParams.WRAP_CONTENT,
            LayoutParams.WRAP_CONTENT,
            Gravity.CENTER
        ))
    }

    fun updateRestrictionState(state: Int, restricted: Boolean) {
        if (restricted) {
            stateBadge.text = DrivingRestrictionGuard.describeState(state)
            visibility = View.VISIBLE
            bringToFront()
        } else {
            visibility = View.GONE
        }
    }
}
