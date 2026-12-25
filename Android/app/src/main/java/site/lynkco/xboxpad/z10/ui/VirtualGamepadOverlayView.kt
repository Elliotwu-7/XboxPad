package site.lynkco.xboxpad.z10.ui

import android.content.Context
import android.graphics.Canvas
import android.graphics.Color
import android.graphics.Paint
import android.graphics.RectF
import android.graphics.Typeface
import android.view.MotionEvent
import android.view.View
import kotlin.math.hypot
import kotlin.math.min

/**
 * Multi-touch translucent virtual Xbox controller overlay for touch-only play on Z10.
 */
class VirtualGamepadOverlayView(
    context: Context,
    private val onButtonChanged: (button: String, pressed: Boolean) -> Unit,
    private val onLeftStickChanged: (x: Float, y: Float) -> Unit,
    private val onRightStickChanged: (x: Float, y: Float) -> Unit
) : View(context) {

    private data class TouchZone(
        val id: String,
        val label: String,
        val cx: Float,
        val cy: Float,
        val radius: Float,
        val isPill: Boolean = false,
        val halfW: Float = radius,
        val halfH: Float = radius,
        val accent: Int = UiColors.EMERALD
    ) {
        fun contains(x: Float, y: Float): Boolean = if (isPill) {
            x >= cx - halfW && x <= cx + halfW && y >= cy - halfH && y <= cy + halfH
        } else {
            hypot(x - cx, y - cy) <= radius * 1.15f
        }
    }

    private val zones = mutableListOf<TouchZone>()
    private var leftStickCx = 0f
    private var leftStickCy = 0f
    private var rightStickCx = 0f
    private var rightStickCy = 0f
    private var stickRadius = 0f

    private var leftStickPointerId = MotionEvent.INVALID_POINTER_ID
    private var rightStickPointerId = MotionEvent.INVALID_POINTER_ID
    private var leftStickX = 0f
    private var leftStickY = 0f
    private var rightStickX = 0f
    private var rightStickY = 0f

    private val pointerButtons = mutableMapOf<Int, String>()
    private val pressedButtons = mutableSetOf<String>()

    private val fillPaint = Paint(Paint.ANTI_ALIAS_FLAG)
    private val strokePaint = Paint(Paint.ANTI_ALIAS_FLAG).apply {
        style = Paint.Style.STROKE
        strokeWidth = context.dpF(1.6f)
    }
    private val textPaint = Paint(Paint.ANTI_ALIAS_FLAG).apply {
        color = Color.argb(235, 242, 247, 245)
        textAlign = Paint.Align.CENTER
        typeface = Typeface.create("sans-serif-medium", Typeface.BOLD)
    }
    private val rect = RectF()

    override fun onSizeChanged(w: Int, h: Int, oldw: Int, oldh: Int) {
        super.onSizeChanged(w, h, oldw, oldh)
        rebuildZones(w.toFloat(), h.toFloat())
    }

    private fun rebuildZones(w: Float, h: Float) {
        zones.clear()
        if (w <= 0f || h <= 0f) return

        stickRadius = min(w * 0.085f, h * 0.145f).coerceIn(context.dpF(64f), context.dpF(110f))
        leftStickCx = w * 0.12f
        leftStickCy = h * 0.72f
        rightStickCx = w * 0.76f
        rightStickCy = h * 0.78f

        val btnR = context.dpF(34f)
        val pillW = context.dpF(58f)
        val pillH = context.dpF(24f)

        // Triggers & Bumpers
        zones.add(TouchZone("lt", "LT", w * 0.10f, h * 0.22f, btnR, true, pillW, pillH))
        zones.add(TouchZone("lb", "LB", w * 0.10f, h * 0.31f, btnR, true, pillW, pillH))
        zones.add(TouchZone("rt", "RT", w * 0.90f, h * 0.22f, btnR, true, pillW, pillH))
        zones.add(TouchZone("rb", "RB", w * 0.90f, h * 0.31f, btnR, true, pillW, pillH))

        // D-Pad
        val dCx = w * 0.26f
        val dCy = h * 0.80f
        val dStep = context.dpF(44f)
        val dR = context.dpF(24f)
        zones.add(TouchZone("up", "↑", dCx, dCy - dStep, dR))
        zones.add(TouchZone("down", "↓", dCx, dCy + dStep, dR))
        zones.add(TouchZone("left", "←", dCx - dStep, dCy, dR))
        zones.add(TouchZone("right", "→", dCx + dStep, dCy, dR))

        // A B X Y
        val fCx = w * 0.88f
        val fCy = h * 0.62f
        val fStep = context.dpF(58f)
        zones.add(TouchZone("a", "A", fCx, fCy + fStep, btnR, accent = Color.parseColor("#10B981")))
        zones.add(TouchZone("b", "B", fCx + fStep, fCy, btnR, accent = Color.parseColor("#EF4444")))
        zones.add(TouchZone("x", "X", fCx - fStep, fCy, btnR, accent = Color.parseColor("#3B82F6")))
        zones.add(TouchZone("y", "Y", fCx, fCy - fStep, btnR, accent = Color.parseColor("#F59E0B")))

        // Center View / Nexus / Menu
        val cY = h * 0.88f
        val smallPillW = context.dpF(42f)
        val smallPillH = context.dpF(20f)
        zones.add(TouchZone("view", "VIEW", w * 0.43f, cY, btnR, true, smallPillW, smallPillH))
        zones.add(TouchZone("nexus", "XBOX", w * 0.50f, cY, context.dpF(26f), accent = UiColors.EMERALD))
        zones.add(TouchZone("menu", "MENU", w * 0.57f, cY, btnR, true, smallPillW, smallPillH))
    }

    override fun onTouchEvent(event: MotionEvent): Boolean {
        val action = event.actionMasked
        val idx = event.actionIndex
        val pointerId = event.getPointerId(idx)

        when (action) {
            MotionEvent.ACTION_DOWN, MotionEvent.ACTION_POINTER_DOWN -> {
                val x = event.getX(idx)
                val y = event.getY(idx)
                if (leftStickPointerId == MotionEvent.INVALID_POINTER_ID &&
                    hypot(x - leftStickCx, y - leftStickCy) <= stickRadius * 1.3f
                ) {
                    leftStickPointerId = pointerId
                    updateStick(true, x, y)
                    return true
                }
                if (rightStickPointerId == MotionEvent.INVALID_POINTER_ID &&
                    hypot(x - rightStickCx, y - rightStickCy) <= stickRadius * 1.3f
                ) {
                    rightStickPointerId = pointerId
                    updateStick(false, x, y)
                    return true
                }
                val hit = zones.firstOrNull { it.contains(x, y) }
                if (hit != null) {
                    pointerButtons[pointerId] = hit.id
                    syncPressedButtons()
                    invalidate()
                    return true
                }
                return false
            }

            MotionEvent.ACTION_MOVE -> {
                var handled = false
                for (i in 0 until event.pointerCount) {
                    val pid = event.getPointerId(i)
                    val x = event.getX(i)
                    val y = event.getY(i)
                    if (pid == leftStickPointerId) {
                        updateStick(true, x, y)
                        handled = true
                    } else if (pid == rightStickPointerId) {
                        updateStick(false, x, y)
                        handled = true
                    }
                }
                return handled
            }

            MotionEvent.ACTION_UP, MotionEvent.ACTION_POINTER_UP, MotionEvent.ACTION_CANCEL -> {
                if (action == MotionEvent.ACTION_CANCEL) {
                    resetAll()
                    return true
                }
                if (pointerId == leftStickPointerId) {
                    leftStickPointerId = MotionEvent.INVALID_POINTER_ID
                    leftStickX = 0f
                    leftStickY = 0f
                    onLeftStickChanged(0f, 0f)
                    invalidate()
                    return true
                }
                if (pointerId == rightStickPointerId) {
                    rightStickPointerId = MotionEvent.INVALID_POINTER_ID
                    rightStickX = 0f
                    rightStickY = 0f
                    onRightStickChanged(0f, 0f)
                    invalidate()
                    return true
                }
                if (pointerButtons.remove(pointerId) != null) {
                    syncPressedButtons()
                    invalidate()
                    return true
                }
                return false
            }
        }
        return false
    }

    private fun updateStick(isLeft: Boolean, x: Float, y: Float) {
        val cx = if (isLeft) leftStickCx else rightStickCx
        val cy = if (isLeft) leftStickCy else rightStickCy
        var dx = (x - cx) / stickRadius
        var dy = (y - cy) / stickRadius
        val mag = hypot(dx, dy)
        if (mag > 1f) {
            dx /= mag
            dy /= mag
        }
        if (isLeft) {
            leftStickX = dx
            leftStickY = dy
            onLeftStickChanged(dx, dy)
        } else {
            rightStickX = dx
            rightStickY = dy
            onRightStickChanged(dx, dy)
        }
        invalidate()
    }

    private fun syncPressedButtons() {
        val next = pointerButtons.values.toSet()
        for (btn in pressedButtons) {
            if (!next.contains(btn)) {
                onButtonChanged(btn, false)
            }
        }
        for (btn in next) {
            if (!pressedButtons.contains(btn)) {
                onButtonChanged(btn, true)
            }
        }
        pressedButtons.clear()
        pressedButtons.addAll(next)
    }

    fun resetAll() {
        leftStickPointerId = MotionEvent.INVALID_POINTER_ID
        rightStickPointerId = MotionEvent.INVALID_POINTER_ID
        leftStickX = 0f
        leftStickY = 0f
        rightStickX = 0f
        rightStickY = 0f
        onLeftStickChanged(0f, 0f)
        onRightStickChanged(0f, 0f)
        pointerButtons.clear()
        for (btn in pressedButtons.toList()) {
            onButtonChanged(btn, false)
        }
        pressedButtons.clear()
        invalidate()
    }

    override fun onDraw(canvas: Canvas) {
        super.onDraw(canvas)
        if (stickRadius <= 0f) return

        drawStick(canvas, leftStickCx, leftStickCy, leftStickX, leftStickY, "L")
        drawStick(canvas, rightStickCx, rightStickCy, rightStickX, rightStickY, "R")

        for (z in zones) {
            val active = pressedButtons.contains(z.id)
            fillPaint.color = if (active) {
                Color.argb(190, Color.red(z.accent), Color.green(z.accent), Color.blue(z.accent))
            } else {
                Color.argb(115, 16, 25, 32)
            }
            strokePaint.color = if (active) z.accent else Color.argb(160, 156, 179, 172)

            if (z.isPill) {
                rect.set(z.cx - z.halfW, z.cy - z.halfH, z.cx + z.halfW, z.cy + z.halfH)
                val r = context.dpF(12f)
                canvas.drawRoundRect(rect, r, r, fillPaint)
                canvas.drawRoundRect(rect, r, r, strokePaint)
            } else {
                canvas.drawCircle(z.cx, z.cy, z.radius, fillPaint)
                canvas.drawCircle(z.cx, z.cy, z.radius, strokePaint)
            }

            textPaint.textSize = if (z.label.length > 2) context.dpF(12f) else context.dpF(18f)
            canvas.drawText(z.label, z.cx, z.cy + textPaint.textSize * 0.35f, textPaint)
        }
    }

    private fun drawStick(canvas: Canvas, cx: Float, cy: Float, nx: Float, ny: Float, tag: String) {
        fillPaint.color = Color.argb(95, 16, 25, 32)
        strokePaint.color = Color.argb(150, 156, 179, 172)
        canvas.drawCircle(cx, cy, stickRadius, fillPaint)
        canvas.drawCircle(cx, cy, stickRadius, strokePaint)

        val knobX = cx + nx * (stickRadius * 0.65f)
        val knobY = cy + ny * (stickRadius * 0.65f)
        fillPaint.color = Color.argb(185, 20, 204, 140)
        canvas.drawCircle(knobX, knobY, stickRadius * 0.34f, fillPaint)
        textPaint.textSize = context.dpF(14f)
        canvas.drawText(tag, knobX, knobY + textPaint.textSize * 0.35f, textPaint)
    }
}
