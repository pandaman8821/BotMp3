package com.botmp3.app

import android.content.Intent


import android.app.AlarmManager
import android.os.Build
import android.os.PowerManager
import android.content.ContentUris
import android.graphics.Bitmap
import android.graphics.BitmapFactory
import android.media.MediaMetadataRetriever
import android.net.Uri
import android.provider.MediaStore
import com.ryanheise.audioservice.AudioServiceActivity
import io.flutter.embedding.engine.FlutterEngine
import io.flutter.plugin.common.MethodChannel
import java.io.ByteArrayOutputStream
import java.io.File
import java.util.concurrent.Executors

/**
 * Actividad principal de BotMp3.
 *
 * Extiende [AudioServiceActivity] (requisito de `audio_service` /
 * `just_audio_background`) y expone un puente con **MediaStore** para que la app
 * importe automáticamente toda la música del dispositivo, sin que el usuario
 * tenga que elegir archivos a mano:
 *
 *  - `queryAudio`  -> lista de pistas (título, artista, álbum, año, duración, ruta/URI)
 *  - `trackArt`    -> carátula de una pista (la del archivo o la de su álbum) como JPG
 */
class MainActivity : AudioServiceActivity() {

    private val channelName = "botmp3/media"
    private val coverExecutor = Executors.newSingleThreadExecutor()
    private val notificationChannelName = "botmp3/notifications"
    private val appInfoChannelName = "botmp3/appinfo"
    private val devicesChannelName = "botmp3/devices"

    override fun configureFlutterEngine(flutterEngine: FlutterEngine) {
        super.configureFlutterEngine(flutterEngine)
        // Avisa a Flutter cuando se conecta/desconecta auriculares o Bluetooth.
        val devicesChannel = MethodChannel(flutterEngine.dartExecutor.binaryMessenger, devicesChannelName)
        AudioDeviceWatcher.iniciar(this, devicesChannel)
        MethodChannel(flutterEngine.dartExecutor.binaryMessenger, channelName)
            .setMethodCallHandler { call, result ->
                when (call.method) {
                    "queryAudio" -> runCatching {
                        queryAudio(call.argument<Boolean>("includeNonMusic") ?: false)
                    }
                        .onSuccess { result.success(it) }
                        .onFailure { result.error("query_failed", it.message, null) }

                    // En otro hilo: abrir cientos de archivos congelaría la pantalla.
                    "trackArt" -> {
                        val trackId = (call.argument<Number>("trackId") ?: -1).toLong()
                        val path = call.argument<String>("path")
                        coverExecutor.execute {
                            val art = runCatching { trackArt(trackId, path) }
                            runOnUiThread {
                                art.onSuccess { result.success(it) }
                                    .onFailure { result.error("art_failed", it.message, null) }
                            }
                        }
                    }

                    else -> result.notImplemented()
                }
            }

        // -------- Notificaciones propias (tendencias musicales) --------
        MethodChannel(flutterEngine.dartExecutor.binaryMessenger, notificationChannelName)
            .setMethodCallHandler { call, result ->
                when (call.method) {
                    "show" -> {
                        val id = (call.argument<Number>("id") ?: 1001).toInt()
                        val title = call.argument<String>("title") ?: "BotMp3"
                        val body = call.argument<String>("body") ?: ""
                        val channelId =
                            call.argument<String>("channelId") ?: NotificationHelper.CHANNEL_ID
                        val channelName =
                            call.argument<String>("channelName") ?: NotificationHelper.CHANNEL_NAME
                        NotificationHelper.show(this, id, title, body, channelId, channelName)
                        result.success(true)
                    }

                    "scheduleDaily" -> {
                        val hour = (call.argument<Number>("hour") ?: 20).toInt()
                        val minute = (call.argument<Number>("minute") ?: 0).toInt()
                        val proxima = java.util.Calendar.getInstance().apply {
                            add(java.util.Calendar.DAY_OF_YEAR, 1)
                            set(java.util.Calendar.HOUR_OF_DAY, hour)
                            set(java.util.Calendar.MINUTE, minute)
                            set(java.util.Calendar.SECOND, 0)
                        }
                        TrendsReminderReceiver.programar(
                            this,
                            AlarmManager.INTERVAL_DAY,
                            proxima.timeInMillis,
                        )
                        result.success(true)
                    }

                    "notificationsEnabled" -> {
                        val manager =
                            getSystemService(android.app.NotificationManager::class.java)
                        result.success(manager?.areNotificationsEnabled() ?: true)
                    }

                    "ignoringBatteryOptimizations" -> {
                        val power = getSystemService(PowerManager::class.java)
                        val libre = if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.M) {
                            power?.isIgnoringBatteryOptimizations(packageName) ?: false
                        } else {
                            true
                        }
                        result.success(libre)
                    }

                    "cancelReminder" -> {
                        TrendsReminderReceiver.cancelar(this)
                        result.success(true)
                    }

                    else -> result.notImplemented()
                }
            }

        // -------- Versión real del APK instalado --------
        MethodChannel(flutterEngine.dartExecutor.binaryMessenger, appInfoChannelName)
            .setMethodCallHandler { call, result ->
                when (call.method) {
                    "version" -> {
                        val info = packageManager.getPackageInfo(packageName, 0)
                        @Suppress("DEPRECATION")
                        val codigo = if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.P) {
                            info.longVersionCode
                        } else {
                            info.versionCode.toLong()
                        }
                        result.success(
                            mapOf(
                                "name" to (info.versionName ?: ""),
                                "code" to codigo,
                            ),
                        )
                    }

                    else -> result.notImplemented()
                }
            }
    }

    /** Devuelve todas las pistas musicales que MediaStore conoce. */
    private fun queryAudio(
        incluirAudiosDeApps: Boolean = false,
    ): List<Map<String, Any?>> {
        val tracks = mutableListOf<Map<String, Any?>>()
        val collection: Uri = if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.Q) {
            MediaStore.Audio.Media.getContentUri(MediaStore.VOLUME_EXTERNAL)
        } else {
            MediaStore.Audio.Media.EXTERNAL_CONTENT_URI
        }

        val projection = arrayOf(
            MediaStore.Audio.Media._ID,
            MediaStore.Audio.Media.TITLE,
            MediaStore.Audio.Media.ARTIST,
            MediaStore.Audio.Media.ALBUM,
            MediaStore.Audio.Media.ALBUM_ID,
            MediaStore.Audio.Media.YEAR,
            MediaStore.Audio.Media.DURATION,
            MediaStore.Audio.Media.SIZE,
            MediaStore.Audio.Media.MIME_TYPE,
            MediaStore.Audio.Media.DATA,
        )
        // Solo música por defecto. Si el usuario activa «importar audios de
        // apps», se incluyen también las pistas que Android no marca como
        // música (notas de voz de WhatsApp, Telegram…), pero no los sonidos
        // cortos del sistema (menos de 15 s).
        val selection = if (incluirAudiosDeApps) {
            "(${MediaStore.Audio.Media.IS_MUSIC} != 0 OR ${MediaStore.Audio.Media.DURATION} >= 15000)"
        } else {
            "${MediaStore.Audio.Media.IS_MUSIC} != 0"
        }
        val sortOrder = "${MediaStore.Audio.Media.ARTIST} COLLATE NOCASE ASC, " +
            "${MediaStore.Audio.Media.TITLE} COLLATE NOCASE ASC"

        contentResolver.query(collection, projection, selection, null, sortOrder)?.use { cursor ->
            while (cursor.moveToNext()) {
                val id = cursor.getLong(0)
                tracks.add(
                    mapOf(
                        "id" to id,
                        "title" to cursor.getString(1),
                        "artist" to cursor.getString(2),
                        "album" to cursor.getString(3),
                        "albumId" to cursor.getLong(4),
                        "year" to cursor.getInt(5),
                        "durationMs" to cursor.getLong(6),
                        "sizeBytes" to cursor.getLong(7),
                        "mimeType" to cursor.getString(8),
                        "path" to cursor.getString(9),
                        "uri" to ContentUris.withAppendedId(collection, id).toString(),
                    ),
                )
            }
        }
        return tracks
    }

    /**
     * Carátula de una pista como JPG, o null si no tiene.
     *
     * Primero la imagen que trae el propio archivo y, si no, la que traiga otra
     * canción de su mismo álbum. No se le pide a Android la miniatura del álbum:
     * cuando no hay imagen devuelve cualquier foto suelta de la carpeta
     * (folder.jpg...) y canciones sin relación acababan con la misma carátula.
     */
    private fun trackArt(trackId: Long, path: String?): ByteArray? {
        val own = embeddedCover { retriever ->
            when {
                trackId > 0 -> retriever.setDataSource(this, trackUri(trackId))
                path.isNullOrEmpty() -> throw IllegalArgumentException("sin ruta")
                path.startsWith("content://") -> retriever.setDataSource(this, Uri.parse(path))
                else -> retriever.setDataSource(path)
            }
        }
        if (own != null) return toJpeg(own)
        if (trackId <= 0) return null
        val albumId = realAlbumId(trackId)
        if (albumId <= 0) return null
        for (other in albumTracks(albumId, except = trackId)) {
            val cover = runCatching {
                embeddedCover { it.setDataSource(this, trackUri(other)) }
            }.getOrNull()
            if (cover != null) return toJpeg(cover)
        }
        return null
    }

    private fun trackUri(trackId: Long): Uri =
        ContentUris.withAppendedId(MediaStore.Audio.Media.EXTERNAL_CONTENT_URI, trackId)

    /** Imagen incrustada en el archivo que abre [open], o null si no trae. */
    private fun embeddedCover(open: (MediaMetadataRetriever) -> Unit): Bitmap? {
        val retriever = MediaMetadataRetriever()
        return try {
            open(retriever)
            retriever.embeddedPicture?.let { decodeCover(it) }
        } finally {
            retriever.release()
        }
    }

    /** Otras canciones del álbum (con unas pocas basta para dar con su imagen). */
    private fun albumTracks(albumId: Long, except: Long): List<Long> {
        val ids = mutableListOf<Long>()
        contentResolver.query(
            MediaStore.Audio.Media.EXTERNAL_CONTENT_URI,
            arrayOf(MediaStore.Audio.Media._ID),
            "${MediaStore.Audio.Media.ALBUM_ID} = ? AND ${MediaStore.Audio.Media._ID} != ?",
            arrayOf(albumId.toString(), except.toString()),
            null,
        )?.use { cursor ->
            while (cursor.moveToNext() && ids.size < 8) ids.add(cursor.getLong(0))
        }
        return ids
    }

    /** Id del álbum de la pista, o -1 si el «álbum» es solo su carpeta. */
    private fun realAlbumId(trackId: Long): Long =
        contentResolver.query(
            MediaStore.Audio.Media.EXTERNAL_CONTENT_URI,
            arrayOf(
                MediaStore.Audio.Media.ALBUM_ID,
                MediaStore.Audio.Media.ALBUM,
                MediaStore.Audio.Media.DATA,
            ),
            "${MediaStore.Audio.Media._ID} = ?",
            arrayOf(trackId.toString()),
            null,
        )?.use { cursor ->
            if (!cursor.moveToFirst()) return@use -1L
            val album = cursor.getString(1)?.trim().orEmpty()
            val folder = cursor.getString(2)?.let { File(it).parentFile?.name }?.trim().orEmpty()
            val unknown = album.isEmpty() || album == MediaStore.UNKNOWN_STRING
            if (unknown || album.equals(folder, ignoreCase = true)) -1L else cursor.getLong(0)
        } ?: -1L

    /** Decodifica la imagen a un tamaño razonable (máximo 800 px por lado). */
    private fun decodeCover(bytes: ByteArray): Bitmap? {
        val options = BitmapFactory.Options().apply { inJustDecodeBounds = true }
        BitmapFactory.decodeByteArray(bytes, 0, bytes.size, options)
        val largest = maxOf(options.outWidth, options.outHeight)
        if (largest <= 0) return null
        options.inJustDecodeBounds = false
        options.inSampleSize = 1
        while (largest / (options.inSampleSize * 2) >= 800) options.inSampleSize *= 2
        val bitmap = BitmapFactory.decodeByteArray(bytes, 0, bytes.size, options) ?: return null
        val side = maxOf(bitmap.width, bitmap.height)
        if (side <= 800) return bitmap
        return Bitmap.createScaledBitmap(
            bitmap,
            maxOf(1, bitmap.width * 800 / side),
            maxOf(1, bitmap.height * 800 / side),
            true,
        )
    }

    private fun toJpeg(bitmap: Bitmap): ByteArray =
        ByteArrayOutputStream().use { output ->
            bitmap.compress(Bitmap.CompressFormat.JPEG, 88, output)
            output.toByteArray()
        }

    override fun onDestroy() {
        AudioDeviceWatcher.detener(this)
        coverExecutor.shutdown()
        super.onDestroy()
    }
}
