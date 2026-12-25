package site.lynkco.xboxpad.z10.ui

import android.content.Context
import android.graphics.Canvas
import android.graphics.Color
import android.graphics.Paint
import android.graphics.RectF
import android.graphics.Typeface
import android.view.View
import site.lynkco.xboxpad.z10.model.GamepadInputState
import kotlin.math.min

/**
 * Live schematic controller visualizer for Gamepad Diagnostics (Xkey BT/USB/uinput testing).
 * Renders analog LT/RT bars, LB/RB, twin stick XY radar circles, D-Pad, View/Xbox/Menu, and A/B/X/Y.
 */
class GamepadVisualizerView(context: Context) : View(context) {
    private var state: GamepadInputState = GamepadInputState()

    private val bgPaint = Paint(Paint.ANTI_ALIAS_FLAG).apply {
        color = Color.parseColor("#0B1218")
        style = Paint.Style.FILL
    }
    private val borderPaint = Paint(Paint.ANTI_ALIAS_FLAG).apply {
        color = UiColors.BORDER_SUBTLE
        style = Paint.Style.STROKE
        strokeWidth = context.dpF(1.5f)
    }
    private val inactivePaint = Paint(Paint.ANTI_ALIAS_FLAG).apply {
        color = Color.parseColor("#16232D")
        style = Paint.Style.FILL
    }
    private val activePaint = Paint(Paint.ANTI_ALIAS_FLAG).apply {
        color = UiColors.EMERALD
        style = Paint.Style.FILL
    }
    private val ringPaint = Paint(Paint.ANTI_ALIAS_FLAG).apply {
        color = Color.parseColor("#2A404F")
        style = Paint.Style.STROKE
        strokeWidth = context.dpF(1.8f)
    }
    private val crosshairPaint = Paint(Paint.ANTI_ALIAS_FLAG).apply {
        color = Color.parseColor("#1F3340")
        style = Paint.Style.STROKE
        strokeWidth = context.dpF(1f)
    }
    private val stickDotPaint = Paint(Paint.ANTI_ALIAS_FLAG).apply {
        color = UiColors.EMERALD_BRIGHT
        style = Paint.Style.FILL
    }
    private val labelPaint = Paint(Paint.ANTI_ALIAS_FLAG).apply {
        color = UiColors.TEXT_PRIMARY
        textAlign = Paint.Align.CENTER
        typeface = Typeface.create("sans-serif-medium", Typeface.BOLD)
    }
    private val monoPaint = Paint(Paint.ANTI_ALIAS_FLAG).apply {
        color = UiColors.TEXT_SECONDARY
        textAlign = Paint.Align.CENTER
        typeface = Typeface.MONOSPACE
    }
    private val rect = RectF()

    fun updateState(newState: GamepadInputState) {
        if (state != newState) {
            state = newState
            invalidate()
        }
    }

    override fun onDraw(canvas: Canvas) {
        super.onDraw(canvas)
        val w = width.toFloat()
        val h = height.toFloat()
        if (w <= 0f || h <= 0f) return

        val pad = context.dpF(18f)
        rect.set(pad / 2f, pad / 2f, w - pad / 2f, h - pad / 2f)
        canvas.drawRoundRect(rect, context.dpF(16f), context.dpF(16f), bgPaint)
        canvas.drawRoundRect(rect, context.dpF(16f), context.dpF(16f), borderPaint)

        val innerW = w - pad * 2f
        val innerH = h - pad * 2f

        // 1. Top Triggers LT / RT analog bars & LB / RB bumpers
        val topBarY = pad + innerH * 0.05f
        val barW = innerW * 0.34f
        val barH = context.dpF(26f)
        drawTriggerBar(canvas, pad + innerW * 0.05f, topBarY, barW, barH, "LT", state.leftTrigger)
        drawTriggerBar(canvas, w - pad - innerW * 0.05f - barW, topBarY, barW, barH, "RT", state.rightTrigger)

        val bumperY = topBarY + barH + context.dpF(12f)
        val bumperH = context.dpF(34f)
        drawButtonPill(canvas, pad + innerW * 0.05f, bumperY, barW, bumperH, "LB", state.leftShoulder)
        drawButtonPill(canvas, w - pad - innerW * 0.05f - barW, bumperY, barW, bumperH, "RB", state.rightShoulder)

        // 2. Center View / Xbox Nexus / Menu cluster
        val centerX = w * 0.5f
        val centerTopY = bumperY + bumperH * 0.5f + context.dpF(4f)
        val nexusR = context.dpF(26f)
        drawCircleButton(canvas, centerX, centerTopY + context.dpF(42f), nexusR, "XBOX", state.nexus, UiColors.EMERALD)
        drawCircleButton(canvas, centerX - context.dpF(74f), centerTopY + context.dpF(42f), context.dpF(19f), "VIEW", state.view, UiColors.EMERALD)
        drawCircleButton(canvas, centerX + context.dpF(74f), centerTopY + context.dpF(42f), context.dpF(19f), "MENU", state.menu, UiColors.EMERALD)

        // 3. Left Stick & Right Stick Radar Circles
        val stickRadius = min(innerW * 0.125f, innerH * 0.22f).coerceIn(context.dpF(48f), context.dpF(88f))
        val lsCx = pad + innerW * 0.21f
        val lsCy = pad + innerH * 0.48f
        drawStickRadar(canvas, lsCx, lsCy, stickRadius, "L3", state.leftThumbX, state.leftThumbY, state.leftThumb)

        val rsCx = pad + innerW * 0.63f
        val rsCy = pad + innerH * 0.72f
        drawStickRadar(canvas, rsCx, rsCy, stickRadius, "R3", state.rightThumbX, state.rightThumbY, state.rightThumb)

        // 4. D-Pad (bottom-left)
        val dpadCx = pad + innerW * 0.37f
        val dpadCy = pad + innerH * 0.72f
        val dSize = context.dpF(34f)
        val dGap = context.dpF(38f)
        drawDpadCell(canvas, dpadCx, dpadCy - dGap, dSize, "↑", state.dpadUp)
        drawDpadCell(canvas, dpadCx, dpadCy + dGap, dSize, "↓", state.dpadDown)
        drawDpadCell(canvas, dpadCx - dGap, dpadCy, dSize, "←", state.dpadLeft)
        drawDpadCell(canvas, dpadCx + dGap, dpadCy, dSize, "→", state.dpadRight)

        // 5. Face buttons A / B / X / Y (right-upper)
        val faceCx = pad + innerW * 0.80f
        val faceCy = pad + innerH * 0.48f
        val faceSpread = context.dpF(46f)
        val faceR = context.dpF(23f)
        drawCircleButton(canvas, faceCx, faceCy + faceSpread, faceR, "A", state.a, Color.parseColor("#10B981"))
        drawCircleButton(canvas, faceCx + faceSpread, faceCy, faceR, "B", state.b, Color.parseColor("#EF4444"))
        drawCircleButton(canvas, faceCx - faceSpread, faceCy, faceR, "X", state.x, Color.parseColor("#3B82F6"))
        drawCircleButton(canvas, faceCx, faceCy - faceSpread, faceR, "Y", state.y, Color.parseColor("#F59E0B"))
    }

    private fun drawTriggerBar(canvas: Canvas, x: Float, y: Float, w: Float, h: Float, label: String, value: Float) {
        val clamped = value.coerceIn(0f, 1f)
        val r = context.dpF(8f)
        rect.set(x, y, x + w, y + h)
        canvas.drawRoundRect(rect, r, r, inactivePaint)
        if (clamped > 0.01f) {
            rect.set(x, y, x + w * clamped, y + h)
            canvas.drawRoundRect(rect, r, r, activePaint)
        }
        rect.set(x, y, x + w, y + h)
        canvas.drawRoundRect(rect, r, r, borderPaint)

        monoPaint.textSize = context.dpF(12f)
        monoPaint.color = if (clamped > 0.45f) Color.parseColor("#04140E") else UiColors.TEXT_PRIMARY
        val pct = (clamped * 100f).toInt()
        canvas.drawText("$label  $pct%", x + w * 0.5f, y + h * 0.67f, monoPaint)
    }

    private fun drawButtonPill(canvas: Canvas, x: Float, y: Float, w: Float, h: Float, label: String, pressed: Boolean) {
        val r = context.dpF(10f)
        rect.set(x, y, x + w, y + h)
        canvas.drawRoundRect(rect, r, r, if (pressed) activePaint else inactivePaint)
        canvas.drawRoundRect(rect, r, r, borderPaint)
        labelPaint.textSize = context.dpF(13f)
        labelPaint.color = if (pressed) Color.parseColor("#04140E") else UiColors.TEXT_PRIMARY
        canvas.drawText(label, x + w * 0.5f, y + h * 0.65f, labelPaint)
    }

    private fun drawDpadCell(canvas: Canvas, cx: Float, cy: Float, size: Float, glyph: String, pressed: Boolean) {
        val half = size * 0.5f
        val r = context.dpF(8f)
        rect.set(cx - half, cy - half, cx + half, cy + half)
        canvas.drawRoundRect(rect, r, r, if (pressed) activePaint else inactivePaint)
        canvas.drawRoundRect(rect, r, r, borderPaint)
        labelPaint.textSize = context.dpF(15f)
        labelPaint.color = if (pressed) Color.parseColor("#04140E") else UiColors.TEXT_PRIMARY
        canvas.drawText(glyph, cx, cy + context.dpF(5f), labelPaint)
    }

    private fun drawCircleButton(
        canvas: Canvas,
        cx: Float,
        cy: Float,
        radius: Float,
        label: String,
        pressed: Boolean,
        accentColor: Int
    ) {
        val fill = Paint(Paint.ANTI_ALIAS_FLAG).apply {
            color = if (pressed) accentColor else Color.parseColor("#16232D")
            style = Paint.Style.FILL
        }
        val stroke = Paint(Paint.ANTI_ALIAS_FLAG).apply {
            color = if (pressed) accentColor else Color.parseColor("#2A404F")
            style = Paint.Style.STROKE
            strokeWidth = context.dpF(2f)
        }
        canvas.drawCircle(cx, cy, radius, fill)
        canvas.drawCircle(cx, cy, radius, stroke)

        labelPaint.textSize = if (label.length > 2) context.dpF(10f) else context.dpF(16f)
        labelPaint.color = if (pressed) Color.parseColor("#04140E") else UiColors.TEXT_PRIMARY
        canvas.drawText(label, cx, cy + labelPaint.textSize * 0.36f, labelPaint)
    }

    private fun drawStickRadar(
        canvas: Canvas,
        cx: Float,
        cy: Float,
        radius: Float,
        name: String,
        axisX: Float,
        axisY: Float,
        clicked: Boolean
    ) {
        canvas.drawCircle(cx, cy, radius, if (clicked) Paint(Paint.ANTI_ALIAS_FLAG).apply { color = UiColors.EMERALD_SOFT } else inactivePaint)
        canvas.drawCircle(cx, cy, radius, ringPaint)
        canvas.drawLine(cx - radius, cy, cx + radius, cy, crosshairPaint)
        canvas.drawLine(cx, cy - radius, cx, cy + radius, crosshairPaint)

        val dotX = cx + axisX.coerceIn(-1f, 1f) * (radius - context.dpF(10f))
        val dotY = cy + axisY.coerceIn(-1f, 1f) * (radius - context.dpF(10f))
        canvas.drawCircle(dotX, dotY, context.dpF(11f), stickDotPaint)

        monoPaint.textSize = context.dpF(11.5f)
        monoPaint.color = UiColors.TEXT_SECONDARY
        val coords = String.format("%s  X:%+.2f  Y:%+.2f", name, axisX, axisY)
        canvas.drawText(coords, cx, cy + radius + context.dpF(18f), monoPaint)
    }
}
