package com.example.raabta

import android.os.StatFs
import android.provider.ContactsContract
import io.flutter.embedding.android.FlutterActivity
import io.flutter.embedding.engine.FlutterEngine
import io.flutter.plugin.common.MethodChannel

class MainActivity : FlutterActivity() {
    override fun configureFlutterEngine(flutterEngine: FlutterEngine) {
        super.configureFlutterEngine(flutterEngine)
        MethodChannel(flutterEngine.dartExecutor.binaryMessenger, "raabta/storage")
            .setMethodCallHandler { call, result ->
                when (call.method) {
                    "freeBytes" -> {
                        try {
                            val stat = StatFs(filesDir.path)
                            result.success(stat.availableBytes)
                        } catch (e: Exception) {
                            result.error("statfs", e.message, null)
                        }
                    }
                    else -> result.notImplemented()
                }
            }
        // Reads the phone's address book (name + number) for contact matching.
        // Runs only after the user grants READ_CONTACTS; data never leaves the phone.
        MethodChannel(flutterEngine.dartExecutor.binaryMessenger, "raabta/contacts")
            .setMethodCallHandler { call, result ->
                if (call.method != "list") {
                    result.notImplemented()
                    return@setMethodCallHandler
                }
                Thread {
                    try {
                        val out = ArrayList<Map<String, String>>()
                        val cursor = contentResolver.query(
                            ContactsContract.CommonDataKinds.Phone.CONTENT_URI,
                            arrayOf(
                                ContactsContract.CommonDataKinds.Phone.DISPLAY_NAME,
                                ContactsContract.CommonDataKinds.Phone.NUMBER
                            ),
                            null, null, null
                        )
                        cursor?.use { c ->
                            val ni = c.getColumnIndex(ContactsContract.CommonDataKinds.Phone.DISPLAY_NAME)
                            val pi = c.getColumnIndex(ContactsContract.CommonDataKinds.Phone.NUMBER)
                            while (c.moveToNext()) {
                                val name = if (ni >= 0) (c.getString(ni) ?: "") else ""
                                val phone = if (pi >= 0) (c.getString(pi) ?: "") else ""
                                if (phone.isNotEmpty()) out.add(mapOf("name" to name, "phone" to phone))
                            }
                        }
                        runOnUiThread { result.success(out) }
                    } catch (e: Exception) {
                        runOnUiThread { result.error("contacts", e.message, null) }
                    }
                }.start()
            }
    }
}
