'Activity - Main.bas (B4A) -- ESEMPIO DI UTILIZZO di MediaSender
'
'Layout "Main" richiesto (crealo nel Designer):
'   - Panel  "pnlCamera"  (occupa l'area di preview della fotocamera)
'   - Button "btnStart"
'   - Button "btnStop"

#Region Project Attributes
	#FullScreen: False
	#IncludeTitle: True
#End Region

Sub Process_Globals
	Private sender As MediaSender
	Private rp As RuntimePermissions
End Sub

Sub Globals
	Private pnlCamera As Panel
	Private btnStart As Button
	Private btnStop As Button
End Sub

Sub Activity_Create(FirstTime As Boolean)
	Activity.LoadLayout("Main")
	
	rp.CheckAndRequest(rp.PERMISSION_CAMERA)
End Sub

Sub Activity_PermissionResult(Permission As String, Result As Boolean)
	If Permission = rp.PERMISSION_CAMERA And Result Then
		rp.CheckAndRequest(rp.PERMISSION_RECORD_AUDIO)
	Else If Permission = rp.PERMISSION_RECORD_AUDIO And Result Then
		sender.Initialize(pnlCamera)
	Else
		ToastMessageShow("Permessi camera/microfono necessari per lo streaming.", True)
	End If
End Sub

Sub btnStart_Click
	sender.StartStreaming
End Sub

Sub btnStop_Click
	sender.StopStreaming
End Sub

Sub Activity_Pause (UserClosed As Boolean)
	If UserClosed Then sender.Release
End Sub
