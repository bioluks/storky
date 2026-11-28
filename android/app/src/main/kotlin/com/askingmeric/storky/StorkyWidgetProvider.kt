package com.askingmeric.storky

import android.appwidget.AppWidgetManager
import android.content.Context
import android.content.SharedPreferences
import android.view.View
import android.widget.RemoteViews
import es.antonborri.home_widget.HomeWidgetLaunchIntent
import es.antonborri.home_widget.HomeWidgetProvider

/** Home-screen widget: HA state, daemons up and busiest subnet. */
class StorkyWidgetProvider : HomeWidgetProvider() {
    override fun onUpdate(
        context: Context,
        appWidgetManager: AppWidgetManager,
        appWidgetIds: IntArray,
        widgetData: SharedPreferences,
    ) {
        val server = widgetData.getString("server", null)
        val ha = widgetData.getString("ha", "–") ?: "–"
        val haOk = widgetData.getBoolean("haOk", true)
        val daemons = widgetData.getString("daemons", "–") ?: "–"
        val util = widgetData.getInt("util", 0)
        val utilSubnet = widgetData.getString("utilSubnet", "") ?: ""
        val problems = widgetData.getInt("problems", 0)

        val ok = context.getColor(R.color.widget_ok)
        val warn = context.getColor(R.color.widget_warn)
        val err = context.getColor(R.color.widget_error)

        for (id in appWidgetIds) {
            val views = RemoteViews(context.packageName, R.layout.storky_widget).apply {
                setOnClickPendingIntent(
                    R.id.widget_root,
                    HomeWidgetLaunchIntent.getActivity(context, MainActivity::class.java),
                )
                if (server == null) {
                    setTextViewText(R.id.widget_server, context.getString(R.string.widget_empty))
                    setViewVisibility(R.id.widget_body, View.GONE)
                } else {
                    setViewVisibility(R.id.widget_body, View.VISIBLE)
                    setTextViewText(R.id.widget_server, server)
                    setTextViewText(R.id.widget_ha, ha)
                    setTextColor(R.id.widget_ha, if (haOk) ok else err)
                    setTextViewText(R.id.widget_daemons, daemons)
                    setTextViewText(R.id.widget_util, "$util %")
                    setTextColor(R.id.widget_util, if (util > 90) err else if (util > 80) warn else ok)
                    setTextViewText(R.id.widget_util_subnet, utilSubnet)
                    setTextViewText(
                        R.id.widget_status,
                        if (problems == 0) context.getString(R.string.widget_all_ok)
                        else context.resources.getQuantityString(R.plurals.widget_problems, problems, problems),
                    )
                    setTextColor(R.id.widget_status, if (problems == 0) ok else err)
                }
            }
            appWidgetManager.updateAppWidget(id, views)
        }
    }
}
