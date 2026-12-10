B4A=true
Group=Default Group
ModulesStructureVersion=1
Type=Class
Version=14.2
@EndOfDesignText@
'Class - MediaSender.bas (B4A)
'Cattura audio (AudioStreamer) e video (CameraExClass) e li invia via UDP broadcast
'sulla porta Protocol.UDP_PORT, usando ADPCMCodec.bas e VideoCodec.bas.
'
'Richiede nel progetto: Protocol.bas, ADPCMCodec.bas, VideoCodec.bas, CameraExClass.bas
'Librerie da aggiungere: AudioStreamer, Camera, Reflection, JavaObject, UDPSocket, Network, RuntimePermissions
'
'IMPORTANTE: nella tua classe CameraExClass devi DECOMMENTARE l'evento di preview,
'cosi' com'e' gia' scritto nel file (era disabilitato di default):
'
'   Sub Camera_Preview (Data() As Byte)
'       If SubExists(target, event & "_preview") Then
'           CallSub2(target, event & "_preview", Data)
'       End If
'   End Sub
'
'senza questo, non arrivano i fotogrammi NV21 dalla fotocamera.

Sub Class_Globals
	Private audioStream As AudioStreamer
	Private cam As CameraExClass
	Private udp As UDPSocket
	Private broadcastAddr As InetAddress
	
	Private prevBlockAvg(1200) As Byte  'deve restare = Protocol.NUM_BLOCKS
	Private frameCounter As Int = 0
	Private sending As Boolean = False
	
	Private previewW As Int
	Private previewH As Int
End Sub

'CameraPanel: un Panel vuoto nel layout, usato dalla libreria Camera per il preview.
Public Sub Initialize(CameraPanel As Panel)
	udp.Initialize("udp", 0, Null)         'porta 0 = socket usato solo per l'invio
	udp.SetBroadcast(True)
	broadcastAddr = udp.ResolveHost("255.255.255.255", "broadcast_resolved")
	
	audioStream.Initialize("audioStream", Protocol.AUDIO_SAMPLE_RATE, False, Protocol.AUDIO_BITS, audioStream.VOLUME_SYSTEM)
	'False = mono (deve combaciare con PlayDataAudio in B4J)
	
	cam.Initialize(CameraPanel, False, Me, "cam")
End Sub

Sub cam_ready(Success As Boolean)
	If Success = False Then
		Log("Fotocamera non disponibile")
		Return
	End If
	
	'sceglie, tra le risoluzioni di preview supportate, quella piu' vicina a quella richiesta
	Dim sizes() As CameraExClass.CameraSize = cam.GetSupportedPreviewSizes
	Dim best As Int = 0
	Dim bestDiff As Long = 0x7FFFFFFF
	For i = 0 To sizes.Length - 1
		Dim d As Long = Abs(sizes(i).Width - Protocol.VIDEO_WIDTH) + Abs(sizes(i).Height - Protocol.VIDEO_HEIGHT)
		If d < bestDiff Then
			bestDiff = d
			best = i
		End If
	Next
	cam.SetPreviewSize(sizes(best).Width, sizes(best).Height)
	cam.CommitParameters
	
	Dim actual As CameraExClass.CameraSize = cam.GetPreviewSize
	previewW = actual.Width
	previewH = actual.Height
	Log($"Preview camera: ${previewW}x${previewH}"$)
	
	cam.StartPreview
End Sub

'Riceve i fotogrammi grezzi dalla fotocamera (formato NV21: i primi W*H byte sono la luminanza Y).
Sub cam_preview(Data() As Byte)
	If sending = False Then Return
	If Data.Length < previewW * previewH Then Return
	
	Dim yPlane(previewW * previewH) As Byte
	Dim bc As ByteConverter
	bc.ArrayCopy(Data, 0, yPlane, 0, previewW * previewH)
	
	Dim small() As Byte = VideoCodec.DownsampleY(yPlane, previewW, previewH)
	
	Dim pktType As Byte
	Dim payload() As Byte
	If frameCounter Mod Protocol.KEYFRAME_INTERVAL = 0 Then
		pktType = Protocol.PKT_VIDEO_KEY
		payload = VideoCodec.EncodeKeyframe(small, prevBlockAvg)
	Else
		pktType = Protocol.PKT_VIDEO_DELTA
		payload = VideoCodec.EncodeDelta(small, prevBlockAvg)
	End If
	frameCounter = frameCounter + 1
	
	SendPacket(pktType, payload)
End Sub

'Riceve i campioni PCM catturati dal microfono.
Sub audioStream_RecordBuffer(Data() As Byte)
	If sending = False Then Return
	Dim payload() As Byte = ADPCMCodec.Encode(Data)
	SendPacket(Protocol.PKT_AUDIO, payload)
End Sub

Private Sub SendPacket(pktType As Byte, payload() As Byte)
	Dim pkt(1 + payload.Length) As Byte
	pkt(0) = pktType
	Dim bc As ByteConverter
	bc.ArrayCopy(payload, 0, pkt, 1, payload.Length)
	Try
		udp.Send(pkt, pkt.Length, broadcastAddr, Protocol.UDP_PORT)
	Catch
		Log("Errore invio UDP: " & LastException)
	End Try
End Sub

Public Sub StartStreaming
	For i = 0 To prevBlockAvg.Length - 1
		prevBlockAvg(i) = 0
	Next
	frameCounter = 0
	sending = True
	audioStream.StartRecording
	audioStream.StartPlaying  'richiesto dal funzionamento interno della libreria
End Sub

Public Sub StopStreaming
	sending = False
	audioStream.StopRecording
	audioStream.StopPlaying
End Sub

Public Sub Release
	StopStreaming
	cam.StopPreview
	cam.Release
	udp.Close
End Sub
