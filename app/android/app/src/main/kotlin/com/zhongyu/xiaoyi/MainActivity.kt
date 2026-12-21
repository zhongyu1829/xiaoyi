package com.zhongyu.xiaoyi

import android.content.Intent
import android.content.pm.PackageManager
import android.graphics.Bitmap
import android.graphics.BitmapFactory
import android.graphics.Matrix
import android.media.ExifInterface
import android.net.Uri
import android.net.ConnectivityManager
import android.net.NetworkCapabilities
import android.os.Bundle
import io.flutter.embedding.android.FlutterActivity
import io.flutter.embedding.engine.FlutterEngine
import io.flutter.plugin.common.MethodCall
import io.flutter.plugin.common.MethodChannel
import java.io.File
import java.util.concurrent.Executors

class MainActivity : FlutterActivity() {
    private lateinit var channel: MethodChannel
    private lateinit var voice: Voice
    private val worker=Executors.newSingleThreadExecutor()
    private val vault by lazy { Vault(applicationContext) }
    private val photoMatcher = lazy { PhotoMatcher(applicationContext) }
    private var picker: Pair<MethodCall,MethodChannel.Result>?=null
    private var connected=false
    private val queued=mutableListOf<Map<String,Any>>()

    override fun configureFlutterEngine(engine: FlutterEngine) {
        super.configureFlutterEngine(engine)
        channel=MethodChannel(engine.dartExecutor.binaryMessenger,"xiaoyi/device")
        voice=Voice(this,channel)
        channel.setMethodCallHandler { call,result ->
            try { route(call,result) } catch (_:Exception) {
                result.error("device","系统服务不可用，请稍后重试",null)
            }
        }
    }
    override fun onCreate(savedInstanceState: Bundle?) {
        super.onCreate(savedInstanceState)
        ConversationCleanupJob.schedule(this)
        if(savedInstanceState==null) handleEntry(intent)
    }
    override fun onNewIntent(intent: Intent) {
        super.onNewIntent(intent)
        handleEntry(intent)
    }
    private fun sendEntry(data: Map<String,Any>) {
        if(connected)channel.invokeMethod("entry",data) else queued.add(data)
    }
    @Suppress("DEPRECATION")
    private fun handleEntry(i:Intent){
        val type=i.action
        if(type=="xiaoyi.widget" && i.getStringExtra("token")==QuickWidget.token(this)){
            val target=i.getStringExtra("target") ?: return
            sendEntry(mapOf("kind" to target))
        }
        if(type!=Intent.ACTION_SEND && type!=Intent.ACTION_SEND_MULTIPLE)return
        val value=i.getCharSequenceExtra(Intent.EXTRA_TEXT)?.toString()?.take(20000).orEmpty()
        val streams=if(type==Intent.ACTION_SEND_MULTIPLE)
            i.getParcelableArrayListExtra<Uri>(Intent.EXTRA_STREAM).orEmpty()
            else listOfNotNull(i.getParcelableExtra<Uri>(Intent.EXTRA_STREAM))
        worker.execute {
            val photos=streams.mapNotNull { uri ->
                runCatching {
                    require(uri.scheme=="content" && uri.authority?.startsWith(packageName)!=true)
                    val tmp=File.createTempFile("incoming-",".img",cacheDir)
                    try {
                        requireNotNull(contentResolver.openInputStream(uri)).use { input ->
                            tmp.outputStream().use { out ->
                                val buf=ByteArray(65536)
                                var total=0
                                while(true){
                                    val n=input.read(buf)
                                    if(n<0)break
                                    total+=n
                                    require(total<=64*1024*1024)
                                    out.write(buf,0,n)
                                }
                            }
                        }
                        compress(tmp,1600).absolutePath
                    } finally {tmp.delete()}
                }.getOrNull()
            }
            runOnUiThread {
                sendEntry(mapOf("kind" to "share","text" to value,"photos" to photos,"errors" to streams.size-photos.size))
            }
        }
    }
    private fun compress(file:File,target:Int):File{
        val opts=BitmapFactory.Options()
        opts.inJustDecodeBounds=true
        BitmapFactory.decodeFile(file.path,opts)
        require(opts.outWidth>0&&opts.outHeight>0)
        opts.inJustDecodeBounds=false
        opts.inSampleSize=1
        while(maxOf(opts.outWidth,opts.outHeight)/opts.inSampleSize > target*2)opts.inSampleSize*=2
        val bitmap=requireNotNull(BitmapFactory.decodeFile(file.path,opts))
        val turn=runCatching { ExifInterface(file.path).getAttributeInt(ExifInterface.TAG_ORIENTATION,1) }.getOrDefault(1)
        val scale=minOf(1f,target.toFloat()/maxOf(bitmap.width,bitmap.height))
        val matrix=Matrix().apply{
            postScale(scale,scale)
            when(turn){
                2->postScale(-1f,1f)
                3->postRotate(180f)
                4->postScale(1f,-1f)
                5->{postRotate(90f);postScale(-1f,1f)}
                6->postRotate(90f)
                7->{postRotate(-90f);postScale(-1f,1f)}
                8->postRotate(-90f)
            }
        }
        val scaled=Bitmap.createBitmap(bitmap,0,0,bitmap.width,bitmap.height,matrix,true)
        val dst=File.createTempFile("xy-photo-",".jpg",cacheDir)
        try {dst.outputStream().use {check(scaled.compress(Bitmap.CompressFormat.JPEG,86,it))}}
        finally {if(scaled!==bitmap)scaled.recycle();bitmap.recycle()}
        return dst
    }

    private fun background(result:MethodChannel.Result,message:String,task:()->Any?){
        worker.execute {
            try {
                val output=task()
                runOnUiThread {result.success(output)}
            }catch(_:Exception){runOnUiThread {result.error("io",message,null)}}
        }
    }
    private fun route(call:MethodCall,reply:MethodChannel.Result){
        when(call.method){
            "home" -> reply.success(filesDir.absolutePath)
            "connect" -> {connected=true;reply.success(queued.toList());queued.clear()}
            "permission" -> voice.requestPermission(reply)
            "listen" -> {
                val stream = (call.arguments as? Map<*, *>)?.get("stream") as? Int
                voice.listen(call.arguments != false, reply, stream)
            }
            "online" -> {
                val manager = getSystemService(ConnectivityManager::class.java)
                val network = manager.getNetworkCapabilities(manager.activeNetwork)
                reply.success(network?.hasCapability(NetworkCapabilities.NET_CAPABILITY_VALIDATED) == true)
            }
            "finish" -> {voice.stopInput();reply.success(null)}
            "cancel" -> {voice.cancel();reply.success(null)}
            "speak" -> voice.speak(call.arguments as String,reply)
            "loadKey" -> background(reply,"无法读取本机密钥"){vault.loadKey()}
            "loadIat" -> background(reply, "无法读取讯飞密钥") { vault.loadKey("iat") }
            "saveIat" -> background(reply, "无法保存讯飞密钥") { vault.saveKey(call.arguments as String, "iat"); null }
            "saveKey" -> background(reply,"无法保存本机密钥"){vault.saveKey(call.arguments as String);null}
            "saveServiceKeys" -> background(reply, "未能保存导入的密钥") {
                val keys = buildMap {
                    for (slot in listOf("api", "iat")) {
                        call.argument<String>(slot)?.let { put(slot, it) }
                    }
                }
                vault.saveKeys(keys)
                null
            }
            "matchPhotos" -> background(reply, "本机图片比对暂时不可用") {
                photoMatcher.value.compare(
                    requireNotNull(call.argument<String>("path")),
                    requireNotNull(call.argument<List<String>>("photos"))
                )
            }
            "prepareImage","previewImage" -> background(reply,"不能读取这张图片，请重新选择"){
                val f=File(call.arguments as String).canonicalFile
                // Android may resolve /data/user/0 and /data/data to the same directory.
                // Compare canonical paths on both sides and only consume picker cache files.
                val cached = f.path.startsWith(cacheDir.canonicalPath + File.separator)
                if(call.method=="prepareImage"){
                    require(cached)
                    try { compress(f,1600).absolutePath } finally { f.delete() }
                } else {
                    require(cached || f.parentFile == File(filesDir, "media").canonicalFile)
                    val preview=compress(f,768)
                    try {preview.readBytes()} finally {preview.delete()}
                }
            }
            "export","import","pickConfig" -> {
                if(picker!=null){reply.error("busy","上次操作尚未结束",null);return}
                val saving=call.method=="export"
                val request=Intent(if(saving)Intent.ACTION_CREATE_DOCUMENT else Intent.ACTION_OPEN_DOCUMENT)
                request.addCategory(Intent.CATEGORY_OPENABLE)
                request.type=if(saving)"application/octet-stream" else "*/*"
                if(saving)request.putExtra(Intent.EXTRA_TITLE,"xiaoyi-${System.currentTimeMillis()}.xybackup")
                try {picker=call to reply;startActivityForResult(request,72)}
                catch(e:Exception){picker=null;throw e}
            }
            else->reply.notImplemented()
        }
    }
    override fun onRequestPermissionsResult(code:Int,permissions:Array<out String>,results:IntArray){
        if(code==71)voice.permissionResult(results.firstOrNull()==PackageManager.PERMISSION_GRANTED)
        else super.onRequestPermissionsResult(code,permissions,results)
    }
    override fun onActivityResult(code:Int,resultCode:Int,data:Intent?){
        if(code!=72){super.onActivityResult(code,resultCode,data);return}
        val (call,reply)=picker ?: return
        picker=null
        val uri=data?.data
        if(resultCode!=RESULT_OK||uri==null){reply.success(null);return}
        if (call.method == "pickConfig") {
            background(reply, "请选取 32 KB 以内的 UTF-8 文本文件") {
                require(uri.scheme == "content")
                requireNotNull(contentResolver.openInputStream(uri)).use { input ->
                    val bytes = ByteArray(32 * 1024 + 1)
                    var size = 0
                    while (size < bytes.size) {
                        val n = input.read(bytes, size, bytes.size - size)
                        if (n < 0) break
                        require(n > 0)
                        size += n
                    }
                    require(size < bytes.size)
                    bytes.decodeToString(endIndex = size, throwOnInvalidSequence = true)
                }
            }
            return
        }
        val pass=call.argument<String>("password")!!
        if(call.method=="export")background(reply,"备份未完成，请检查存储空间"){
            vault.export(uri,pass,call.argument<String>("payload")!!,call.argument<List<String>>("photos")!!)
            true
        }else background(reply,"解密或校验失败，请检查备份文件和密码"){
            vault.importFile(uri,pass)
        }
    }
    override fun onStop() {
        if(::voice.isInitialized)voice.cancel()
        super.onStop()
    }
    override fun onDestroy() {
        if(::voice.isInitialized)voice.dispose()
        worker.execute { if (photoMatcher.isInitialized()) photoMatcher.value.close() }
        worker.shutdown()
        super.onDestroy()
    }
}
