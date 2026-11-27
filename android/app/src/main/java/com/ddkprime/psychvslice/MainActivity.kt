package com.ddkprime.psychvslice

import android.app.Activity
import android.os.Bundle
import android.content.Intent
import android.net.Uri
import android.view.Gravity
import android.view.View
import android.widget.*
import java.io.File
import java.util.concurrent.Executors

class MainActivity : Activity() {
    private val pool = Executors.newSingleThreadExecutor()
    private lateinit var status: TextView
    private lateinit var log: TextView
    private lateinit var convert: Button
    private var input: Uri? = null
    private var pendingReport = ""
    private val pickZip = 41
    private val saveZip = 42

    override fun onCreate(savedInstanceState: Bundle?) {
        super.onCreate(savedInstanceState)
        val root = LinearLayout(this).apply {
            orientation = LinearLayout.VERTICAL
            setPadding(24, 26, 24, 20)
        }
        root.addView(TextView(this).apply { text = "Psych Engine → V-Slice"; textSize = 24f; setTypeface(null, 1) })
        root.addView(TextView(this).apply {
            text = "Конвертация ZIP-модов офлайн. Большие архивы обрабатываются с диска, без загрузки всего мода в память."
            textSize = 15f; setPadding(0, 12, 0, 18)
        })
        val choose = Button(this).apply { text = "1. Выбрать ZIP мода" }
        root.addView(choose)
        status = TextView(this).apply { text = "Архив не выбран"; setPadding(0, 12, 0, 12) }
        root.addView(status)
        val keep = CheckBox(this).apply {
            text = "Сохранить оригинальные файлы в legacy-assets (увеличит результат)"
            isChecked = true
        }
        root.addView(keep)
        convert = Button(this).apply { text = "2. Конвертировать и сохранить ZIP"; isEnabled = false }
        root.addView(convert)
        val share = Button(this).apply { text = "Поделиться отчётом"; isEnabled = false }
        root.addView(share)
        log = TextView(this).apply { textSize = 13f; setPadding(0, 14, 0, 0) }
        val scroll = ScrollView(this).apply { addView(log) }
        root.addView(scroll, LinearLayout.LayoutParams(-1, 0, 1f))
        setContentView(root)

        choose.setOnClickListener {
            startActivityForResult(Intent(Intent.ACTION_OPEN_DOCUMENT).apply {
                addCategory(Intent.CATEGORY_OPENABLE)
                type = "application/zip"
                putExtra(Intent.EXTRA_MIME_TYPES, arrayOf("application/zip", "application/octet-stream", "application/x-zip-compressed"))
            }, pickZip)
        }
        convert.setOnClickListener {
            val uri = input ?: return@setOnClickListener
            startActivityForResult(Intent(Intent.ACTION_CREATE_DOCUMENT).apply {
                addCategory(Intent.CATEGORY_OPENABLE)
                type = "application/zip"
                putExtra(Intent.EXTRA_TITLE, "converted-vslice.zip")
            }, saveZip)
            pendingReport = ""
        }
        share.setOnClickListener {
            if (pendingReport.isNotBlank()) startActivity(Intent.createChooser(Intent(Intent.ACTION_SEND).apply {
                type = "text/plain"; putExtra(Intent.EXTRA_TEXT, pendingReport)
            }, "Поделиться отчётом"))
        }
        // The output document picker response is handled below; keep choice for conversion.
        convert.tag = keep
    }

    override fun onActivityResult(requestCode: Int, resultCode: Int, data: Intent?) {
        super.onActivityResult(requestCode, resultCode, data)
        if (resultCode != RESULT_OK || data?.data == null) return
        if (requestCode == pickZip) {
            input = data.data
            contentResolver.takePersistableUriPermission(data.data!!, Intent.FLAG_GRANT_READ_URI_PERMISSION)
            status.text = "Выбран: " + (data.data!!.lastPathSegment ?: "ZIP")
            convert.isEnabled = true
        } else if (requestCode == saveZip) {
            val source = input ?: return
            val output = data.data!!
            val keepLegacy = (convert.tag as CheckBox).isChecked
            convert.isEnabled = false
            status.text = "Копирование архива во временный файл…"
            pool.execute {
                try {
                    val result = PsychConverter.run(contentResolver, source, output, keepLegacy) { msg ->
                        runOnUiThread { status.text = msg }
                    }
                    pendingReport = result
                    runOnUiThread {
                        status.text = "Готово. Отчёт записан в ZIP."
                        log.text = result
                        convert.isEnabled = true
                        findShareButton()?.isEnabled = true
                    }
                } catch (e: Exception) {
                    val message = "Ошибка: ${e.javaClass.simpleName}: ${e.message ?: "неизвестная ошибка"}"
                    pendingReport = message
                    runOnUiThread { status.text = message; log.text = message; convert.isEnabled = true; findShareButton()?.isEnabled = true }
                }
            }
        }
    }

    private fun findShareButton(): Button? {
        val root = (findViewById<View>(android.R.id.content) as? android.view.ViewGroup)?.getChildAt(0) as? LinearLayout ?: return null
        return (0 until root.childCount).mapNotNull { root.getChildAt(it) as? Button }.firstOrNull { it.text == "Поделиться отчётом" }
    }

    override fun onDestroy() { pool.shutdownNow(); super.onDestroy() }
}
