package com.android.zdtd.service

sealed class NotificationEvent {
  data object RequestPostNotificationsPermission : NotificationEvent()
}
