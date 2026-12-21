package com.zhongyu.xiaoyi

import android.app.PendingIntent
import android.appwidget.AppWidgetManager
import android.appwidget.AppWidgetProvider
import android.content.Context
import android.content.Intent
import android.widget.RemoteViews
import java.util.UUID

class QuickWidget : AppWidgetProvider() {
    companion object {
        fun token(context: Context): String {
            val prefs=context.getSharedPreferences("widget",Context.MODE_PRIVATE)
            return prefs.getString("action",null) ?: UUID.randomUUID().toString().also {
                prefs.edit().putString("action",it).apply()
            }
        }
    }
    override fun onUpdate(context: Context, manager: AppWidgetManager, ids: IntArray) {
        val views=RemoteViews(context.packageName,R.layout.shortcuts)
        for((id,kind) in mapOf(R.id.speak to "speak", R.id.photo to "camera", R.id.lookup to "search")){
            val action=Intent(context,MainActivity::class.java).apply {
                this.action="xiaoyi.widget"
                flags=Intent.FLAG_ACTIVITY_NEW_TASK or Intent.FLAG_ACTIVITY_CLEAR_TOP
                putExtra("target",kind)
                putExtra("token",token(context))
            }
            views.setOnClickPendingIntent(id,PendingIntent.getActivity(context,id,action,
                PendingIntent.FLAG_UPDATE_CURRENT or PendingIntent.FLAG_IMMUTABLE))
        }
        manager.updateAppWidget(ids,views)
    }
}
