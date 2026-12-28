package dev.zedlink.app

import android.content.Intent
import android.graphics.Bitmap
import android.graphics.BitmapFactory
import android.util.Base64
import android.widget.Toast
import androidx.activity.compose.rememberLauncherForActivityResult
import androidx.activity.result.contract.ActivityResultContracts
import androidx.compose.foundation.Image
import androidx.compose.foundation.clickable
import androidx.compose.foundation.gestures.detectTransformGestures
import androidx.compose.foundation.layout.*
import androidx.compose.foundation.lazy.grid.GridCells
import androidx.compose.foundation.lazy.grid.LazyVerticalGrid
import androidx.compose.foundation.lazy.grid.items
import androidx.compose.material3.*
import androidx.compose.runtime.*
import androidx.compose.ui.Alignment
import androidx.compose.ui.Modifier
import androidx.compose.ui.draw.clipToBounds
import androidx.compose.ui.geometry.Offset
import androidx.compose.ui.graphics.asImageBitmap
import androidx.compose.ui.graphics.graphicsLayer
import androidx.compose.ui.input.pointer.pointerInput
import androidx.compose.ui.platform.LocalContext
import androidx.compose.ui.unit.dp
import androidx.compose.ui.window.Dialog
import androidx.compose.ui.window.DialogProperties
import androidx.core.content.FileProvider
import java.io.File
import kotlinx.coroutines.CancellationException
import kotlinx.coroutines.Dispatchers
import kotlinx.coroutines.launch
import kotlinx.coroutines.withContext
import org.json.JSONObject

internal data class ImageSource(
    val scope: List<String?>, val entryIndex: Int? = null, val id: String? = null, val path: String? = null,
    val page: String? = null,
) {
    val method get() = when { page != null -> "page.preview"; path != null -> "project.image"; else -> "thread.image" }
    val label get() = page ?: path?.substringAfterLast('/') ?: "Image from message " + ((entryIndex ?: 0) + 1)
}

internal fun supportsImagePath(path: String) =
    path.substringAfterLast('.', "").lowercase() in setOf("png", "jpeg", "jpg", "webp")

internal data class ImagePayload(val bytes: ByteArray, val mime: String, val bitmap: Bitmap)

internal fun decodeImagePayload(response: JSONObject): ImagePayload {
    val mime = response.getString("mime_type")
    require(mime in setOf("image/png", "image/jpeg", "image/webp"))
    val data = response.getString("data")
    require(data.length in 1..2796204)
    val bytes = Base64.decode(data, Base64.DEFAULT)
    require(bytes.size in 1..2097152)
    val bounds = BitmapFactory.Options().apply { inJustDecodeBounds = true }
    BitmapFactory.decodeByteArray(bytes, 0, bytes.size, bounds)
    require(bounds.outWidth in 1..8192 && bounds.outHeight in 1..8192 &&
        bounds.outWidth * bounds.outHeight <= 16_000_000)
    return ImagePayload(bytes, mime, checkNotNull(BitmapFactory.decodeByteArray(bytes, 0, bytes.size)))
}

@Composable
internal fun ConversationImages(snapshot: ThreadSnapshot, model: ZedLinkViewModel, close: () -> Unit) {
    val scope = projectAccessScope(model.state)
    val images = remember(scope, snapshot.entryStartIndex, snapshot.entryMeta) {
        snapshot.entryMeta.flatMapIndexed { offset, meta ->
            meta?.imageIds.orEmpty().map { ImageSource(scope, snapshot.entryStartIndex + offset, it) }
        }.reversed()
    }
    Dialog(onDismissRequest = close, properties = DialogProperties(usePlatformDefaultWidth = false)) {
        Surface(Modifier.fillMaxSize()) {
            Column(Modifier.padding(12.dp)) {
                Row(verticalAlignment = Alignment.CenterVertically) {
                    Text("Conversation images", Modifier.weight(1f), style = MaterialTheme.typography.titleLarge)
                    TextButton(onClick = close) { Text("Done") }
                }
                if (snapshot.hasOlderEntries) TextButton(onClick = { model.loadEarlierHistory() }) {
                    Text("Load earlier messages")
                }
                if (images.isEmpty()) Text("No images in loaded messages")
                LazyVerticalGrid(columns = GridCells.Adaptive(144.dp)) {
                    items(images, key = { it.entryIndex.toString() + "-" + it.id }) { source ->
                        ImageThumbnail(source, model)
                    }
                }
            }
        }
    }
}

@Composable
private fun LoadedImage(source: ImageSource, model: ZedLinkViewModel, thumbnail: Boolean,
                        content: @Composable (ImagePayload) -> Unit) {
    var payload by remember(source) { mutableStateOf<ImagePayload?>(null) }
    var failure by remember(source) { mutableStateOf<String?>(null) }
    var failed by remember(source) { mutableStateOf(false) }
    var attempt by remember(source) { mutableIntStateOf(0) }
    LaunchedEffect(source, attempt) {
        failed = false
        try {
            payload = model.fetchImage(source, thumbnail)
        } catch (cancelled: CancellationException) {
            throw cancelled
        } catch (error: Exception) {
            failure = (error as? GatewayException)?.message
            failed = true
        }
    }
    val loaded = payload
    when {
        loaded != null -> content(loaded)
        !failed -> CircularProgressIndicator()
        thumbnail -> Text("Open image")
        else -> Column(Modifier.padding(24.dp)) {
            if (source.page != null) Text(failure ?: "Page unavailable. Update the gateway and check project access.")
            else Text("Image unavailable. Check your connection and exposure. PNG, JPEG and WebP up to 2 MiB and 16 megapixels are supported.")
            TextButton(onClick = { attempt++ }) { Text("Retry") }
        }
    }
}

@Composable
internal fun ImageThumbnail(source: ImageSource, model: ZedLinkViewModel) {
    var viewing by remember(source) { mutableStateOf(false) }
    Surface(modifier = Modifier.padding(6.dp).fillMaxWidth().height(156.dp)
        .clickable(onClickLabel = "Open image") { viewing = true }, shape = MaterialTheme.shapes.medium,
        color = MaterialTheme.colorScheme.surfaceVariant) {
        Box(contentAlignment = Alignment.Center) {
            LoadedImage(source, model, true) { image ->
                Image(image.bitmap.asImageBitmap(), source.label, Modifier.fillMaxSize())
            }
        }
    }
    if (viewing) ImageViewer(source, model) { viewing = false }
}

@Composable
internal fun ImageViewer(source: ImageSource, model: ZedLinkViewModel, close: () -> Unit) {
    var refresh by remember(source) { mutableIntStateOf(0) }
    Dialog(onDismissRequest = close, properties = DialogProperties(usePlatformDefaultWidth = false)) {
        Surface(Modifier.fillMaxSize()) {
            Column {
                Row(Modifier.padding(horizontal = 12.dp), verticalAlignment = Alignment.CenterVertically) {
                    Column(Modifier.weight(1f)) {
                        if (source.page != null) Text("Read-only · Desktop snapshot", style = MaterialTheme.typography.labelSmall)
                        Text(source.label, maxLines = 2)
                    }
                    if (source.page != null) TextButton(onClick = { refresh++ }) { Text("Refresh") }
                    TextButton(onClick = close) { Text("Done") }
                }
                key(refresh) {
                    Box(Modifier.weight(1f).fillMaxWidth(), contentAlignment = Alignment.Center) {
                        LoadedImage(source, model, false) { image ->
                            Column {
                                var scale by remember { mutableFloatStateOf(1f) }
                                var offset by remember { mutableStateOf(Offset.Zero) }
                                Box(Modifier.fillMaxWidth().weight(1f).clipToBounds().pointerInput(source) {
                                    detectTransformGestures { _, pan, zoom, _ ->
                                        scale = (scale * zoom).coerceIn(1f, 8f)
                                        val x = size.width * (scale - 1) / 2
                                        val y = size.height * (scale - 1) / 2
                                        offset = Offset((offset.x + pan.x).coerceIn(-x, x), (offset.y + pan.y).coerceIn(-y, y))
                                    }
                                }) {
                                    Image(image.bitmap.asImageBitmap(), source.label, Modifier.fillMaxSize().graphicsLayer {
                                        scaleX = scale
                                        scaleY = scale
                                        translationX = offset.x
                                        translationY = offset.y
                                    })
                                }
                                Row(Modifier.fillMaxWidth(), horizontalArrangement = Arrangement.SpaceEvenly) {
                                    TextButton(onClick = { offset = Offset.Zero; scale = if (scale > 1) 1f else 2f }) {
                                        Text(if (scale > 1) "Fit" else "Zoom")
                                    }
                                    ImageActions(image)
                                }
                            }
                        }
                    }
                }
            }
        }
    }
}

@Composable
private fun ImageActions(image: ImagePayload) {
    val context = LocalContext.current
    val scope = rememberCoroutineScope()
    val extension = image.mime.substringAfter('/')
    fun perform(action: suspend () -> Unit) {
        scope.launch {
            try {
                action()
            } catch (cancelled: CancellationException) {
                throw cancelled
            } catch (_: Exception) {
                Toast.makeText(context, "Could not export image", Toast.LENGTH_SHORT).show()
            }
        }
    }
    val save = rememberLauncherForActivityResult(ActivityResultContracts.CreateDocument(image.mime)) { uri ->
        if (uri != null) perform {
            withContext(Dispatchers.IO) {
                checkNotNull(context.contentResolver.openOutputStream(uri)).use { it.write(image.bytes) }
            }
        }
    }
    TextButton(onClick = { save.launch("zedlink-image." + extension) }) { Text("Save") }
    TextButton(onClick = {
        perform {
            val uri = withContext(Dispatchers.IO) {
                val folder = File(context.cacheDir, "shared-images")
                check(folder.isDirectory || folder.mkdirs())
                folder.listFiles()?.filter { it.lastModified() < System.currentTimeMillis() - 3600000L }
                    ?.forEach { it.delete() }
                val file = File.createTempFile("image-", "." + extension, folder)
                file.writeBytes(image.bytes)
                FileProvider.getUriForFile(context, context.packageName + ".images", file)
            }
            val intent = Intent(Intent.ACTION_SEND).apply {
                type = image.mime
                putExtra(Intent.EXTRA_STREAM, uri)
                addFlags(Intent.FLAG_GRANT_READ_URI_PERMISSION)
            }
            context.startActivity(Intent.createChooser(intent, "Share image"))
        }
    }) { Text("Share") }
}
