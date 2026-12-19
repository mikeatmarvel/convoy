package com.marvelapps.convoy.car

import android.content.Context
import android.graphics.Bitmap
import android.graphics.Canvas
import android.graphics.Color
import android.graphics.Paint
import android.graphics.Typeface
import android.util.DisplayMetrics
import androidx.car.app.model.CarIcon
import androidx.core.content.ContextCompat
import androidx.core.graphics.drawable.IconCompat
import com.marvelapps.convoy.R

/**
 * Convoy's map pins, the same on the car's Google map and on Convoy's own map:
 *  - a round badge in the car's own color (picked in Settings › Pin color; until then a color
 *    from its account, so it's the same on every car),
 *  - the first two letters of its @name (this car: the Convoy car instead),
 *  - a ring: green while its position is live, grey once it's a few minutes old.
 * Drawn as images, so the car never swaps the colors.
 */
object MapPins {
    private const val SIZE = 128
    private val LIVE_RING = Color.parseColor("#188038")   // design token "success"
    private val STALE_RING = Color.parseColor("#9AA0A6")  // design token "ink-muted" (dark)
    private val cache = HashMap<String, Bitmap>()

    /** The car's pin color: its chosen one, else one picked from its account so it's stable everywhere. */
    fun colorOf(acct: String, chosen: String?): Int =
        chosen?.let { runCatching { Color.parseColor(it) }.getOrNull() }
            ?: Color.parseColor(PinColors.PALETTE[Math.floorMod(acct.hashCode(), PinColors.PALETTE.size)].second)

    /** The badge text: the first two letters of the @name ("mantaran" → "MA"). Two read best at pin size. */
    fun label(handle: String?): String {
        val clean = handle.orEmpty().filter { it.isLetterOrDigit() }.uppercase()
        return clean.take(2).ifEmpty { "?" }
    }

    fun meBitmap(ctx: Context, color: Int): Bitmap = cache.getOrPut("me:$color") {
        badge(color, LIVE_RING) { canvas ->
            val glyph = ContextCompat.getDrawable(ctx, R.drawable.ic_car)!!.mutate()
            glyph.setTint(Color.WHITE)
            val inset = (SIZE * 0.3f).toInt()
            glyph.setBounds(inset, inset, SIZE - inset, SIZE - inset)
            glyph.draw(canvas)
        }
    }

    fun personBitmap(handle: String?, color: Int, live: Boolean): Bitmap {
        val text = label(handle)
        return cache.getOrPut("p:$text:$color:$live") {
            badge(color, if (live) LIVE_RING else STALE_RING) { canvas ->
                val paint = Paint(Paint.ANTI_ALIAS_FLAG).apply {
                    this.color = Color.WHITE
                    typeface = Typeface.create(Typeface.DEFAULT, Typeface.BOLD)
                    textAlign = Paint.Align.CENTER
                    textSize = SIZE * 0.40f
                }
                val y = SIZE / 2f - (paint.descent() + paint.ascent()) / 2f
                canvas.drawText(text, SIZE / 2f, y, paint)
            }
        }
    }

    /** A swatch for the color picker: the badge with this car's letters, in [color]. */
    fun swatch(handle: String?, color: Int): CarIcon = icon(personBitmap(handle, color, live = true))

    fun me(ctx: Context, color: Int): CarIcon = icon(meBitmap(ctx, color))
    fun person(handle: String?, color: Int, live: Boolean): CarIcon = icon(personBitmap(handle, color, live))

    /** Image id for Convoy's own map (MapLibre), matching [meBitmap] / [personBitmap]. */
    fun imageId(self: Boolean, handle: String?, color: Int, live: Boolean) =
        if (self) "pin-me-$color" else "pin-${label(handle)}-$color-$live"

    private fun icon(bmp: Bitmap) = CarIcon.Builder(IconCompat.createWithBitmap(bmp)).build()

    private fun badge(fill: Int, ring: Int, content: (Canvas) -> Unit): Bitmap {
        val bmp = Bitmap.createBitmap(SIZE, SIZE, Bitmap.Config.ARGB_8888)
        // 128 px at xhdpi = 64 dp on Convoy's map, whatever the car's screen density.
        bmp.density = DisplayMetrics.DENSITY_XHIGH
        val canvas = Canvas(bmp)
        val r = SIZE / 2f
        val paint = Paint(Paint.ANTI_ALIAS_FLAG)
        // Status ring, white gap, then the car's color: readable on light and dark maps.
        paint.color = ring; canvas.drawCircle(r, r, r, paint)
        paint.color = Color.WHITE; canvas.drawCircle(r, r, r - 9f, paint)
        paint.color = fill; canvas.drawCircle(r, r, r - 15f, paint)
        content(canvas)
        return bmp
    }
}
