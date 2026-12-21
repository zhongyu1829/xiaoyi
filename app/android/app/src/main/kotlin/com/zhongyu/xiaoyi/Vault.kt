package com.zhongyu.xiaoyi

import android.content.Context
import android.net.Uri
import android.security.keystore.KeyGenParameterSpec
import android.security.keystore.KeyProperties
import android.util.Base64
import java.io.*
import java.security.KeyStore
import java.security.SecureRandom
import java.util.zip.ZipEntry
import java.util.zip.ZipInputStream
import java.util.zip.ZipOutputStream
import javax.crypto.*
import javax.crypto.spec.GCMParameterSpec
import javax.crypto.spec.PBEKeySpec
import javax.crypto.spec.SecretKeySpec

/** Device credential and portable, password-encrypted backup use separate keys. */
class Vault(private val context: Context) {
    private val pref = context.getSharedPreferences("device", Context.MODE_PRIVATE)
    private val media = File(context.filesDir,"media")
    private val image = Regex("[0-9a-f]{32}\\.jpg")
    private val random = SecureRandom()
    private val marker = "XIAOYI01".toByteArray()
    private val algorithm = "AES/GCM/NoPadding"

    private fun deviceKey(): SecretKey {
        val alias="xiaoyi.api"
        val store=KeyStore.getInstance("AndroidKeyStore").apply { load(null) }
        val old=store.getKey(alias,null) as? SecretKey
        if (old!=null) return old
        val gen=KeyGenerator.getInstance(KeyProperties.KEY_ALGORITHM_AES,"AndroidKeyStore")
        gen.init(KeyGenParameterSpec.Builder(alias,KeyProperties.PURPOSE_ENCRYPT or KeyProperties.PURPOSE_DECRYPT)
            .setBlockModes(KeyProperties.BLOCK_MODE_GCM)
            .setEncryptionPaddings(KeyProperties.ENCRYPTION_PADDING_NONE).build())
        return gen.generateKey()
    }
    fun saveKey(text: String, slot: String = "api") = saveKeys(mapOf(slot to text))

    fun saveKeys(keys: Map<String, String>) {
        require(keys.isNotEmpty() && keys.keys.all { it == "api" || it == "iat" })
        val edit = pref.edit()
        for ((slot, text) in keys) {
            if (text.isBlank()) {
                edit.remove(slot)
            } else {
                val cipher = Cipher.getInstance(algorithm)
                cipher.init(Cipher.ENCRYPT_MODE, deviceKey())
                val bytes = cipher.iv + cipher.doFinal(text.toByteArray())
                edit.putString(slot, Base64.encodeToString(bytes, Base64.NO_WRAP))
            }
        }
        check(edit.commit())
    }
    fun loadKey(slot: String = "api"): String {
        val value=pref.getString(slot,null) ?: return ""
        val data=Base64.decode(value, Base64.NO_WRAP)
        val c=Cipher.getInstance(algorithm)
        c.init(Cipher.DECRYPT_MODE,deviceKey(),GCMParameterSpec(128,data,0,12))
        return String(c.doFinal(data,12,data.size-12),Charsets.UTF_8)
    }

    private fun key(password:String,salt:ByteArray): SecretKey {
        val spec=PBEKeySpec(password.toCharArray(),salt,600000,256)
        return try {
            SecretKeySpec(SecretKeyFactory.getInstance("PBKDF2WithHmacSHA256").generateSecret(spec).encoded,"AES")
        } finally { spec.clearPassword() }
    }
    fun export(uri: Uri,password:String,body:String,photos:List<String>) {
        val salt=ByteArray(16).also(random::nextBytes)
        val nonce=ByteArray(12).also(random::nextBytes)
        val cipher=Cipher.getInstance(algorithm)
        cipher.init(Cipher.ENCRYPT_MODE,key(password,salt),GCMParameterSpec(128,nonce))
        val output=requireNotNull(context.contentResolver.openOutputStream(uri,"wt"))
        output.buffered().use { stream ->
            stream.write(marker+salt+nonce)
            ZipOutputStream(CipherOutputStream(stream,cipher)).use { zip ->
                zip.putNextEntry(ZipEntry("data.json"))
                zip.write(body.toByteArray())
                zip.closeEntry()
                for(name in photos.distinct()){
                    require(image.matches(name))
                    zip.putNextEntry(ZipEntry(name))
                    File(media,name).inputStream().use { it.copyTo(zip) }
                    zip.closeEntry()
                }
            }
        }
    }
    fun importFile(uri: Uri,password:String): Map<String,String> {
        val tmp=File.createTempFile("import-", ".zip",context.cacheDir)
        val stage=File(context.cacheDir,"stage-"+java.util.UUID.randomUUID())
        try {
            DataInputStream(requireNotNull(context.contentResolver.openInputStream(uri)).buffered()).use { input ->
                fun readBytes(n:Int)=ByteArray(n).also { input.readFully(it) }
                require(marker.contentEquals(readBytes(marker.size)))
                val cipher=Cipher.getInstance(algorithm)
                cipher.init(Cipher.DECRYPT_MODE,key(password,readBytes(16)),GCMParameterSpec(128,readBytes(12)))
                tmp.outputStream().buffered().use { out ->
                    val buffer=ByteArray(65536)
                    while(true) {
                        val n=input.read(buffer)
                        if(n<0) break
                        cipher.update(buffer,0,n)?.let { out.write(it) }
                    }
                    // Authenticate the entire archive before reading any entry.
                    out.write(cipher.doFinal())
                }
            }
            check(stage.mkdir())
            ZipInputStream(tmp.inputStream().buffered()).use { zip ->
                while(true) {
                    val entry=zip.nextEntry ?: break
                    require(entry.name=="data.json" || image.matches(entry.name))
                    val out=File(stage,entry.name)
                    require(out.createNewFile())
                    out.outputStream().use { zip.copyTo(it) }
                }
            }
            return mapOf("payload" to File(stage,"data.json").readText(),"folder" to stage.absolutePath)
        } catch(e:Exception) {
            stage.deleteRecursively()
            throw e
        } finally { tmp.delete() }
    }
}
