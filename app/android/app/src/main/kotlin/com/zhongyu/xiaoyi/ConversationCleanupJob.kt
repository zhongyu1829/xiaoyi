package com.zhongyu.xiaoyi

import android.app.job.JobInfo
import android.app.job.JobParameters
import android.app.job.JobScheduler
import android.app.job.JobService
import android.content.ComponentName
import android.content.Context
import android.database.sqlite.SQLiteDatabase
import android.os.Handler
import android.os.Looper
import java.io.File
import java.util.concurrent.TimeUnit
import kotlin.concurrent.thread

/** The background job only opens the conversation store, never the memory library. */
class ConversationCleanupJob : JobService() {
    companion object {
        private const val JOB_ID = 3015

        fun schedule(context: Context) {
            // Foreground checks still enforce expiry if a device disallows this job.
            runCatching {
                val scheduler = context.getSystemService(JobScheduler::class.java) ?: return
                if (scheduler.getPendingJob(JOB_ID) != null) return
                val component = ComponentName(context, ConversationCleanupJob::class.java)
                scheduler.schedule(
                    JobInfo.Builder(JOB_ID, component)
                        .setPeriodic(TimeUnit.DAYS.toMillis(1))
                        .setPersisted(true)
                        .build()
                )
            }
        }

        internal fun removeExpired(file: File, now: Long): Int {
            if (!file.isFile) return 0
            return SQLiteDatabase.openDatabase(
                file.absolutePath, null, SQLiteDatabase.OPEN_READWRITE,
                { /* Leave a damaged database intact. */ }
            ).use { db ->
                db.delete("chat_turns", "expires <= ?", arrayOf(now.toString()))
            }
        }
    }

    private var task: Thread? = null

    override fun onStartJob(params: JobParameters): Boolean {
        val history = File(filesDir, "conversations.db")
        val main = Handler(Looper.getMainLooper())
        task = thread(name = "conversation-cleanup") {
            val retry = runCatching { removeExpired(history, System.currentTimeMillis()) }.isFailure
            val worker = Thread.currentThread()
            main.post {
                if (task === worker) {
                    task = null
                    jobFinished(params, retry)
                }
            }
        }
        return true
    }

    override fun onStopJob(params: JobParameters): Boolean {
        task?.interrupt()
        task = null
        return true
    }
}
