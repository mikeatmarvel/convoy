package com.marvelapps.convoy.car

import com.marvelapps.convoy.data.ServerClock
import android.app.Presentation
import android.graphics.Point
import android.graphics.PointF
import android.graphics.Rect
import android.hardware.display.DisplayManager
import android.hardware.display.VirtualDisplay
import android.util.Log
import androidx.car.app.CarContext
import androidx.car.app.SurfaceCallback
import androidx.car.app.SurfaceContainer
import com.marvelapps.convoy.R
import com.marvelapps.convoy.data.Vehicle
import org.maplibre.android.camera.CameraUpdateFactory
import org.maplibre.android.geometry.LatLng
import org.maplibre.android.geometry.LatLngBounds
import org.maplibre.android.maps.MapLibreMap
import org.maplibre.android.maps.MapLibreMapOptions
import org.maplibre.android.maps.MapView
import org.maplibre.android.maps.Style
import org.maplibre.android.style.expressions.Expression
import org.maplibre.android.style.layers.Property
import org.maplibre.android.style.layers.PropertyFactory.textAllowOverlap
import org.maplibre.android.style.layers.PropertyFactory.textAnchor
import org.maplibre.android.style.layers.PropertyFactory.textColor
import org.maplibre.android.style.layers.PropertyFactory.textField
import com.marvelapps.convoy.data.Freshness
import org.maplibre.android.style.layers.PropertyFactory.iconIgnorePlacement
import org.maplibre.android.style.layers.PropertyFactory.iconAllowOverlap
import org.maplibre.android.style.layers.PropertyFactory.iconSize
import org.maplibre.android.style.layers.PropertyFactory.iconImage
import org.maplibre.android.style.layers.PropertyFactory.textFont
import org.maplibre.android.style.layers.PropertyFactory.textHaloColor
import org.maplibre.android.style.layers.PropertyFactory.textHaloWidth
import org.maplibre.android.style.layers.PropertyFactory.textIgnorePlacement
import org.maplibre.android.style.layers.PropertyFactory.textOffset
import org.maplibre.android.style.layers.PropertyFactory.textSize
import org.maplibre.android.style.layers.SymbolLayer
import org.maplibre.android.style.sources.GeoJsonSource
import org.maplibre.geojson.Feature
import org.maplibre.geojson.FeatureCollection
import kotlin.math.ln

/**
 * Renders a MapLibre (open-source) map onto the car host's Surface.
 *
 * The Car App Library hands us a raw Surface; we attach it to a VirtualDisplay and put a
 * regular MapLibre MapView on a Presentation shown on that display. Gestures from the host
 * (pan, pinch, tap) arrive through SurfaceCallback and are applied to the map camera.
 */
class MapRenderer(private val carContext: CarContext) : SurfaceCallback {

    private var virtualDisplay: VirtualDisplay? = null
    private var presentation: Presentation? = null
    private var mapView: MapView? = null
    private var map: MapLibreMap? = null
    private var style: Style? = null
    private var styleIsDark = false

    private var surfaceWidth = 0
    private var surfaceDensity = 1f
    private var surfaceHeight = 0
    private var visibleArea: Rect? = null

    private var vehicles: List<Vehicle> = emptyList()
    private var didInitialFit = false
    /** Car the camera is following (tapped in the list or on the map). Cleared by panning. */
    private var followId: String? = null
    private var userPanned = false

    // ---- SurfaceCallback -------------------------------------------------------------------

    override fun onSurfaceAvailable(container: SurfaceContainer) {
        val surface = container.surface ?: return
        release()
        surfaceWidth = container.width
        surfaceHeight = container.height
        surfaceDensity = container.dpi / 160f

        val dm = carContext.getSystemService(DisplayManager::class.java)
        val vd = dm.createVirtualDisplay(
            "ConvoyMap", container.width, container.height, container.dpi, surface,
            DisplayManager.VIRTUAL_DISPLAY_FLAG_OWN_CONTENT_ONLY,
        )
        virtualDisplay = vd

        val p = Presentation(carContext, vd.display)
        val options = MapLibreMapOptions.createFromAttributes(p.context)
            .textureMode(true)
            .compassEnabled(false)
            .logoEnabled(false)
            .attributionEnabled(true)
        val mv = MapView(p.context, options)
        p.setContentView(mv)
        mv.onCreate(null)
        p.show()
        mv.onStart()
        mv.onResume()
        presentation = p
        mapView = mv

        mv.getMapAsync { m ->
            map = m
            m.uiSettings.setAllGesturesEnabled(false) // host owns touch
            // Never zoom out so far that the world shows twice side by side: one world must at
            // least fill the screen's width. And keep the camera off the edges of the world.
            m.setMinZoomPreference(minZoomForOneWorld())
            m.setLatLngBoundsForCameraTarget(LatLngBounds.from(85.0, 180.0, -85.0, -180.0))
            loadStyle()
        }
    }

    override fun onVisibleAreaChanged(visibleArea: Rect) {
        this.visibleArea = visibleArea
    }

    override fun onStableAreaChanged(stableArea: Rect) = Unit

    override fun onSurfaceDestroyed(container: SurfaceContainer) = release()

    override fun onScroll(distanceX: Float, distanceY: Float) {
        userPanned = true
        followId = null
        map?.scrollBy(-distanceX, -distanceY)
    }

    override fun onFling(velocityX: Float, velocityY: Float) {
        userPanned = true
        followId = null
        map?.scrollBy(velocityX * 0.15f, velocityY * 0.15f, 400)
    }

    override fun onScale(focusX: Float, focusY: Float, scaleFactor: Float) {
        val m = map ?: return
        val focus = Point(focusX.toInt(), focusY.toInt())
        // The host reports a double-tap as a negative scale factor.
        val amount = if (scaleFactor <= 0f) 1.0 else ln(scaleFactor.toDouble()) / ln(2.0)
        m.moveCamera(CameraUpdateFactory.zoomBy(amount, focus))
    }

    override fun onClick(x: Float, y: Float) {
        val m = map ?: return
        val hit = m.queryRenderedFeatures(PointF(x, y), LAYER_DOT).firstOrNull()
        hit?.getStringProperty("id")?.let { focus(it) }
    }

    // ---- Public API ------------------------------------------------------------------------

    fun setVehicles(list: List<Vehicle>) {
        vehicles = list
        pushData()
        val self = list.firstOrNull { it.isThisCar && it.hasFix }
        if (followId == null && !userPanned && self != null) {
            followId = "self"
        }
        val followed = followId?.let { id -> list.firstOrNull { it.id == id && it.hasFix } }
        if (followed != null) {
            val target = LatLng(followed.lat!!, followed.lng!!)
            val m = map ?: return
            if (!didInitialFit) {
                didInitialFit = true
                m.animateCamera(CameraUpdateFactory.newLatLngZoom(target, 16.0), 700)
            } else {
                m.easeCamera(CameraUpdateFactory.newLatLng(target), 800)
            }
        } else if (!didInitialFit && style != null && list.any { it.hasFix }) {
            fitAll(animate = false)
        }
    }

    fun focus(id: String) {
        val v = vehicles.firstOrNull { it.id == id && it.hasFix } ?: return
        if (id == "self") {
            userPanned = false
        }
        followId = id
        map?.animateCamera(CameraUpdateFactory.newLatLngZoom(LatLng(v.lat!!, v.lng!!), 16.0), 700)
    }

    /** Is the map following [id] right now (until the driver pans or fits)? */
    fun isFollowing(id: String) = followId == id

        fun zoomBy(delta: Double) {
        map?.animateCamera(CameraUpdateFactory.zoomBy(delta), 300)
    }

    fun fitAll(animate: Boolean) {
        val m = map ?: return
        userPanned = true
        followId = null
        // Fit to recent positions only. Cars stay put when parked, so they always count; a person
        // whose phone last reported hours ago may be anywhere and shouldn't pull the map out.
        // This car always counts. If nothing is recent, fall back to everything.
        val now = ServerClock.now()
        val withFix = vehicles.filter { it.hasFix }
        val recent = withFix.filter { !it.isPerson || it.isThisCar || now - it.ts < STALE_FOR_FIT_MS }
        val points = recent.ifEmpty { withFix }.map { LatLng(it.lat!!, it.lng!!) }
        if (points.isEmpty()) return
        followId = null
        didInitialFit = true
        val update = if (points.size == 1) {
            CameraUpdateFactory.newLatLngZoom(points.first(), 15.0)
        } else {
            val area = visibleArea ?: Rect(0, 0, surfaceWidth, surfaceHeight)
            val pad = 96
            // The list panel covers the left of the screen. Keep at least half the width for the
            // pins, so a wide panel can't push the zoom out to the whole planet.
            val maxSide = surfaceWidth / 4
            val bounds = LatLngBounds.Builder().includes(points).build()
            val camera = m.getCameraForLatLngBounds(
                bounds,
                intArrayOf(
                    (area.left + pad).coerceAtMost(maxSide * 2),
                    (area.top + pad).coerceAtMost(surfaceHeight / 4),
                    ((surfaceWidth - area.right).coerceAtLeast(0) + pad).coerceAtMost(maxSide),
                    ((surfaceHeight - area.bottom).coerceAtLeast(0) + pad).coerceAtMost(surfaceHeight / 4),
                ),
            )
            if (camera != null) {
                CameraUpdateFactory.newCameraPosition(
                    org.maplibre.android.camera.CameraPosition.Builder(camera)
                        .zoom(camera.zoom.coerceIn(minZoomForOneWorld(), 15.0))
                        .build()
                )
            } else {
                CameraUpdateFactory.newLatLngBounds(bounds, pad)
            }
        }
        if (animate) m.animateCamera(update, 600) else m.moveCamera(update)
    }

    /** The zoom at which one copy of the world is exactly as wide as the screen. */
    private fun minZoomForOneWorld(): Double {
        val worldAtZ0 = 512.0 * surfaceDensity.coerceAtLeast(0.5f)
        return (ln(surfaceWidth / worldAtZ0) / ln(2.0)).coerceAtLeast(0.0)
    }

    fun onDayNightChanged() {
        if (carContext.isDarkMode != styleIsDark) loadStyle()
    }

    fun release() {
        mapView?.let {
            runCatching {
                it.onPause(); it.onStop(); it.onDestroy()
            }.onFailure { e -> Log.w(TAG, "MapView teardown", e) }
        }
        presentation?.dismiss()
        virtualDisplay?.release()
        mapView = null
        presentation = null
        virtualDisplay = null
        map = null
        style = null
    }

    // ---- Internals -------------------------------------------------------------------------

    private fun loadStyle() {
        val m = map ?: return
        styleIsDark = carContext.isDarkMode
        val url = carContext.getString(if (styleIsDark) R.string.map_style_night else R.string.map_style_day)
        style = null
        m.setStyle(Style.Builder().fromUri(url)) { s ->
            addVehicleLayers(s)
            style = s
            pushData()
            if (!didInitialFit) fitAll(animate = false)
        }
    }

    private fun addVehicleLayers(s: Style) {
        s.addSource(GeoJsonSource(SOURCE))
        // The same badges as on the car's Google map (MapPins): the car's color, its letters, and a
        // green ring while live. Images are added to the style as they're needed (pushData).
        s.addLayer(
            SymbolLayer(LAYER_DOT, SOURCE).withProperties(
                iconImage(Expression.get("icon")),
                iconSize(0.85f),
                iconAllowOverlap(true),
                iconIgnorePlacement(true),
            )
        )
        s.addLayer(
            SymbolLayer(LAYER_LABEL, SOURCE).withProperties(
                textField(Expression.get("name")),
                textFont(arrayOf("Noto Sans Bold")),
                // Large enough to read at a glance from the driver's seat.
                textSize(26f),
                textOffset(arrayOf(0f, 1.3f)),
                textAnchor(Property.TEXT_ANCHOR_TOP),
                textColor(if (styleIsDark) ConvoyTokens.INK_DARK else ConvoyTokens.INK_LIGHT),
                textHaloColor(if (styleIsDark) ConvoyTokens.SURFACE_DARK else ConvoyTokens.SURFACE_LIGHT),
                textHaloWidth(3f),
                textAllowOverlap(true),
                textIgnorePlacement(true),
            )
        )
    }

    private fun pushData() {
        val st = style ?: return
        val source = st.getSourceAs<GeoJsonSource>(SOURCE) ?: return
        val now = ServerClock.now()
        val features = vehicles.filter { it.hasFix }.map { v ->
            val color = v.color?.let { runCatching { android.graphics.Color.parseColor(it) }.getOrNull() } ?: MapPins.colorOf(v.id, null)
            val handle = v.name.removePrefix("@")
            val live = v.isThisCar || Freshness.of(v.ts, now) == Freshness.LIVE
            val id = MapPins.imageId(v.isThisCar, handle, color, live)
            if (st.getImage(id) == null) {
                st.addImage(id, if (v.isThisCar) MapPins.meBitmap(carContext, color) else MapPins.personBitmap(handle, color, live))
            }
            Feature.fromGeometry(org.maplibre.geojson.Point.fromLngLat(v.lng!!, v.lat!!)).apply {
                addStringProperty("id", v.id)
                addStringProperty("name", if (v.isThisCar && v.name.isBlank()) "This car" else v.name)
                addBooleanProperty("self", v.isThisCar)
                addStringProperty("icon", id)
            }
        }
        source.setGeoJson(FeatureCollection.fromFeatures(features))
    }

    private companion object {
        /** People not heard from in this long are left out of "fit all". */
        const val STALE_FOR_FIT_MS = 3 * 60 * 60 * 1000L

        const val TAG = "MapRenderer"
        const val SOURCE = "vehicles"
        const val LAYER_DOT = "vehicles-dot"
        const val LAYER_LABEL = "vehicles-label"
    }
}
