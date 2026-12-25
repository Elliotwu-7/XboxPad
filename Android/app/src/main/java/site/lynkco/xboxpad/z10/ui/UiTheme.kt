package site.lynkco.xboxpad.z10.ui

import android.app.Activity
import android.content.Context
import android.content.res.ColorStateList
import android.graphics.Color
import android.graphics.PixelFormat
import android.graphics.Typeface
import android.graphics.drawable.GradientDrawable
import android.graphics.drawable.StateListDrawable
import android.os.Build
import android.util.TypedValue
import android.view.Gravity
import android.view.View
import android.view.WindowInsets
import android.view.WindowInsetsController
import android.view.WindowManager
import android.widget.Button
import android.widget.TextView

object UiColors {
    val BG_CANVAS = Color.parseColor("#080D11")
    val BG_SURFACE = Color.parseColor("#101920")
    val BG_ELEVATED = Color.parseColor("#16222B")
    val BG_INPUT = Color.parseColor("#0C1318")
    val BORDER_SUBTLE = Color.parseColor("#1F303B")
    val BORDER_FOCUS = Color.parseColor("#14CC8C")
    val EMERALD = Color.parseColor("#10B981")
    val EMERALD_BRIGHT = Color.parseColor("#14CC8C")
    val EMERALD_PRESSED = Color.parseColor("#0D9668")
    val EMERALD_SOFT = Color.parseColor("#143129")
    val TEXT_PRIMARY = Color.parseColor("#F2F7F5")
    val TEXT_SECONDARY = Color.parseColor("#9CB3AC")
    val TEXT_MUTED = Color.parseColor("#647D75")
    val AMBER = Color.parseColor("#F59E0B")
    val AMBER_SOFT = Color.parseColor("#2B210E")
    val RED = Color.parseColor("#EF4444")
    val RED_SOFT = Color.parseColor("#2F1418")
    val BLUE = Color.parseColor("#38BDF8")
}

fun Context.dp(value: Int): Int =
    TypedValue.applyDimension(TypedValue.COMPLEX_UNIT_DIP, value.toFloat(), resources.displayMetrics).toInt()

fun Context.dpF(value: Float): Float =
    TypedValue.applyDimension(TypedValue.COMPLEX_UNIT_DIP, value, resources.displayMetrics)

fun applyZ10WindowBaseline(activity: Activity, rootView: View) {
    activity.window.setFormat(PixelFormat.OPAQUE)
    activity.window.addFlags(WindowManager.LayoutParams.FLAG_KEEP_SCREEN_ON)
    rootView.importantForAccessibility = View.IMPORTANT_FOR_ACCESSIBILITY_NO_HIDE_DESCENDANTS
    enterImmersiveMode(activity)
}

fun enterImmersiveMode(activity: Activity) {
    if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.R) {
        activity.window.setDecorFitsSystemWindows(false)
        activity.window.insetsController?.let { controller ->
            controller.hide(WindowInsets.Type.statusBars() or WindowInsets.Type.navigationBars())
            controller.systemBarsBehavior =
                WindowInsetsController.BEHAVIOR_SHOW_TRANSIENT_BARS_BY_SWIPE
        }
    } else {
        @Suppress("DEPRECATION")
        activity.window.decorView.systemUiVisibility = (
            View.SYSTEM_UI_FLAG_IMMERSIVE_STICKY
                or View.SYSTEM_UI_FLAG_FULLSCREEN
                or View.SYSTEM_UI_FLAG_HIDE_NAVIGATION
                or View.SYSTEM_UI_FLAG_LAYOUT_FULLSCREEN
                or View.SYSTEM_UI_FLAG_LAYOUT_HIDE_NAVIGATION
                or View.SYSTEM_UI_FLAG_LAYOUT_STABLE
            )
    }
}

fun makeCardDrawable(
    context: Context,
    fillColor: Int = UiColors.BG_SURFACE,
    borderColor: Int = UiColors.BORDER_SUBTLE,
    radiusDp: Int = 14,
    strokeDp: Int = 1
): GradientDrawable = GradientDrawable().apply {
    shape = GradientDrawable.RECTANGLE
    cornerRadius = context.dpF(radiusDp.toFloat())
    setColor(fillColor)
    if (strokeDp > 0) {
        setStroke(context.dp(strokeDp), borderColor)
    }
}

fun makeInteractiveDrawable(
    context: Context,
    normalFill: Int,
    pressedFill: Int,
    normalBorder: Int,
    focusBorder: Int = UiColors.BORDER_FOCUS,
    radiusDp: Int = 12
): StateListDrawable {
    val focused = makeCardDrawable(context, pressedFill, focusBorder, radiusDp, 2)
    val pressed = makeCardDrawable(context, pressedFill, focusBorder, radiusDp, 1)
    val normal = makeCardDrawable(context, normalFill, normalBorder, radiusDp, 1)
    return StateListDrawable().apply {
        addState(intArrayOf(android.R.attr.state_pressed), pressed)
        addState(intArrayOf(android.R.attr.state_focused), focused)
        addState(intArrayOf(), normal)
    }
}

fun makePrimaryButton(context: Context, label: String, onClick: () -> Unit): Button =
    Button(context).apply {
        text = label
        isAllCaps = false
        setTextColor(Color.parseColor("#04140E"))
        setTextSize(TypedValue.COMPLEX_UNIT_SP, 16f)
        typeface = Typeface.create("sans-serif-medium", Typeface.BOLD)
        gravity = Gravity.CENTER
        minHeight = context.dp(48)
        minimumHeight = context.dp(48)
        setPadding(context.dp(22), context.dp(10), context.dp(22), context.dp(10))
        background = makeInteractiveDrawable(
            context,
            normalFill = UiColors.EMERALD,
            pressedFill = UiColors.EMERALD_BRIGHT,
            normalBorder = UiColors.EMERALD,
            focusBorder = Color.WHITE,
            radiusDp = 12
        )
        isFocusable = true
        stateListAnimator = null
        setOnClickListener { onClick() }
    }

fun makeSecondaryButton(context: Context, label: String, onClick: () -> Unit): Button =
    Button(context).apply {
        text = label
        isAllCaps = false
        setTextColor(UiColors.TEXT_PRIMARY)
        setTextSize(TypedValue.COMPLEX_UNIT_SP, 15f)
        typeface = Typeface.create("sans-serif-medium", Typeface.NORMAL)
        gravity = Gravity.CENTER
        minHeight = context.dp(48)
        minimumHeight = context.dp(48)
        setPadding(context.dp(18), context.dp(10), context.dp(18), context.dp(10))
        background = makeInteractiveDrawable(
            context,
            normalFill = UiColors.BG_ELEVATED,
            pressedFill = Color.parseColor("#1E303C"),
            normalBorder = UiColors.BORDER_SUBTLE,
            focusBorder = UiColors.BORDER_FOCUS,
            radiusDp = 12
        )
        isFocusable = true
        stateListAnimator = null
        setOnClickListener { onClick() }
    }

fun makeDangerButton(context: Context, label: String, onClick: () -> Unit): Button =
    Button(context).apply {
        text = label
        isAllCaps = false
        setTextColor(Color.parseColor("#FCA5A5"))
        setTextSize(TypedValue.COMPLEX_UNIT_SP, 15f)
        typeface = Typeface.create("sans-serif-medium", Typeface.NORMAL)
        gravity = Gravity.CENTER
        minHeight = context.dp(46)
        minimumHeight = context.dp(46)
        setPadding(context.dp(18), context.dp(10), context.dp(18), context.dp(10))
        background = makeInteractiveDrawable(
            context,
            normalFill = UiColors.RED_SOFT,
            pressedFill = Color.parseColor("#471B21"),
            normalBorder = Color.parseColor("#5F232A"),
            focusBorder = UiColors.RED,
            radiusDp = 12
        )
        isFocusable = true
        stateListAnimator = null
        setOnClickListener { onClick() }
    }

fun makePillBadge(context: Context, text: String, textColor: Int, bgColor: Int, borderColor: Int): TextView =
    TextView(context).apply {
        this.text = text
        setTextColor(textColor)
        setTextSize(TypedValue.COMPLEX_UNIT_SP, 13f)
        typeface = Typeface.create("sans-serif-medium", Typeface.NORMAL)
        setPadding(context.dp(12), context.dp(5), context.dp(12), context.dp(5))
        background = makeCardDrawable(context, bgColor, borderColor, radiusDp = 999, strokeDp = 1)
    }

fun makeSectionHeading(context: Context, title: String): TextView =
    TextView(context).apply {
        text = title
        setTextColor(UiColors.TEXT_PRIMARY)
        setTextSize(TypedValue.COMPLEX_UNIT_SP, 20f)
        typeface = Typeface.create("sans-serif-medium", Typeface.BOLD)
        letterSpacing = -0.02f
    }

fun makeBodyLabel(context: Context, text: String, sizeSp: Float = 14f, color: Int = UiColors.TEXT_SECONDARY): TextView =
    TextView(context).apply {
        this.text = text
        setTextColor(color)
        setTextSize(TypedValue.COMPLEX_UNIT_SP, sizeSp)
    }

fun makeTabularText(context: Context, initial: String, sizeSp: Float = 14f, color: Int = UiColors.TEXT_PRIMARY): TextView =
    TextView(context).apply {
        text = initial
        setTextColor(color)
        setTextSize(TypedValue.COMPLEX_UNIT_SP, sizeSp)
        typeface = Typeface.MONOSPACE
        fontFeatureSettings = "tnum"
    }

fun applyEmeraldSwitchColors(sw: androidx.appcompat.widget.SwitchCompat) {
    sw.thumbTintList = ColorStateList(
        arrayOf(intArrayOf(android.R.attr.state_checked), intArrayOf()),
        intArrayOf(UiColors.EMERALD_BRIGHT, Color.parseColor("#94A3B8"))
    )
    sw.trackTintList = ColorStateList(
        arrayOf(intArrayOf(android.R.attr.state_checked), intArrayOf()),
        intArrayOf(UiColors.EMERALD_SOFT, Color.parseColor("#1E2C36"))
    )
}
