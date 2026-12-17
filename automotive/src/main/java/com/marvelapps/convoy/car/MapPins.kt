package com.marvelapps.convoy.car

import android.content.Context
import android.graphics.Bitmap
import android.graphics.Canvas
import android.graphics.Color
import android.graphics.Paint
import android.graphics.Typeface
import androidx.car.app.model.CarIcon
import androidx.core.content.ContextCompat
import androidx.core.graphics.drawable.IconCompat
import com.marvelapps.convoy.R

/**
 * Convoy's own markers for the car's Google map (PlaceListMapTemplate).
 *
 * The car's map allows either an icon or a label of at most 3 characters, and an icon wins over
 * a label. So the label is drawn into Convoy's own marker image: a round badge in that person's
 * color with the first letters of their @name, and this car as the Convoy car on brand blue.
 * Images are used as-is by the car (no tinting), so colors stay exactly as drawn.
 */
object MapPins {
    private const val SIZE = 128
    private val cache = HashMap<String, CarIcon>()

    /** This car: the Convoy car on brand blue. */
    fun me(ctx: Context): CarIcon = cache.getOrPut("me") {
        badge(ConvoyTokens.BRAND) { canvas ->
            val glyph = ContextCompat.getDrawable(ctx, R.drawable.ic_car)!!.mutate()
            glyph.setTint(Color.WHITE)
            val inset = SIZE / 4
            glyph.setBounds(inset, inset, SIZE - inset, SIZE - inset)
            glyph.draw(canvas)
        }
    }

    /** Someone sharing with this car: their color, with the first letters of their @name. */
    fun person(acct: String, handle: String?): CarIcon {
        val text = label(handle)
        return cache.getOrPut("p:$acct:$text") {
            val color = Color.parseColor(PinColors.PALETTE[Math.floorMod(acct.hashCode(), PinColors.PALETTE.size)].second)
            badge(color) { canvas ->
                val paint = Paint(Paint.ANTI_ALIAS_FLAG).apply {
                    this.color = Color.WHITE
                    typeface = Typeface.create(Typeface.DEFAULT, Typeface.BOLD)
                    textAlign = Paint.Align.CENTER
                    textSize = if (text.length <= 2) SIZE * 0.46f else SIZE * 0.34f
                }
                val y = SIZE / 2f - (paint.descent() + paint.ascent()) / 2f
                canvas.drawText(text, SIZE / 2f, y, paint)
            }
        }
    }

    /** The badge text: the first two letters of the @name ("mantaran" → "MA"). Two read best at pin size. */
    fun label(handle: String?): String {
        val clean = handle.orEmpty().filter { it.isLetterOrDigit() }.uppercase()
        return clean.take(2).ifEmpty { "?" }
    }

    private fun badge(fill: Int, content: (Canvas) -> Unit): CarIcon {
        val bmp = Bitmap.createBitmap(SIZE, SIZE, Bitmap.Config.ARGB_8888)
        val canvas = Canvas(bmp)
        val r = SIZE / 2f
        val paint = Paint(Paint.ANTI_ALIAS_FLAG)
        // Soft shadow ring, white border, then the color: readable on light and dark map styles.
        paint.color = Color.argb(70, 0, 0, 0); canvas.drawCircle(r, r, r, paint)
        paint.color = Color.WHITE; canvas.drawCircle(r, r, r - 4f, paint)
        paint.color = fill; canvas.drawCircle(r, r, r - 12f, paint)
        content(canvas)
        return CarIcon.Builder(IconCompat.createWithBitmap(bmp)).build()
    }
}
