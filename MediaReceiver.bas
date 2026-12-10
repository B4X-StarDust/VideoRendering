B4i=true
Group=Default Group
ModulesStructureVersion=1
Type=Class
Version=10.31
@EndOfDesignText@
'Class - MediaReceiver.bas (B4i, progetto RICEVITORE)
'Riceve i pacchetti UDP sulla porta Protocol.UDP_PORT (broadcast o diretti):
' - Audio (PKT_AUDIO): decodifica ADPCM e lo riproduce con PlayDataAudio.
' - Video (PKT_VIDEO_JPEG / PKT_VIDEO_TILE): delegato a VideoRx, che li mostra nella ImageView.
'Il trasmettitore decide modalita' e qualita' dal suo Setup: qui non c'e' nulla da configurare.
'
'Richiede nel progetto: Protocol.bas, ADPCMCodec.bas, PlayDataAudio.bas, VideoRx.bas
'Librerie: iCore (Timer, ByteConverter, NativeObject), iNet (UDPSocket)

Sub Class_Globals
	Private udp As UDPSocket
	Private player As PlayDataAudio
	Private video As VideoRx
	Private bc As ByteConverter
	Private tmr As Timer
	Private running As Boolean = False
	'--- diagnostica rete (si stampa ogni 2 secondi) ---
	Private cntAudio As Int = 0
	Private cntVideo As Int = 0
	Private lastLen As Int = 0
	Private maxLen As Int = 0
	Private realMax As Int = 0
	Private fragCur As Int = 0     'payload massimo dei frammenti non ultimi, finestra corrente
	Private fragPrev As Int = 0    'idem, finestra precedente
End Sub

Public Sub Initialize(TargetImageView As ImageView)
	player.Initialize
	player.StartAudioPlayer
	
	video.Initialize(TargetImageView)
	
	tmr.Initialize("tmr", 2000)
	tmr.Enabled = True
	
	'DA VERIFICARE con l'autocomplete: se l'IDE chiede un terzo parametro
	'(dimensione del buffer) aggiungi ", 8192" come in B4A e B4J.
	udp.Initialize("udp", Protocol.UDP_PORT,8192)
	running = True
	Log($"In ascolto su UDP ${Protocol.UDP_PORT}"$)
End Sub

Public Sub IsRunning As Boolean
	Return running
End Sub

Sub udp_PacketArrived (Packet As UDPPacket)
	'ATTENZIONE: su B4i Packet.Data e' l'INTERO buffer del socket (8192 byte), non solo il datagram:
	'i dati veri stanno all'inizio, il resto e' zero. Si ricava quindi la lunghezza vera dal contenuto.
	Dim data() As Byte = Packet.Data
	Dim length As Int = data.Length
	If length < 3 Then Return
	lastLen = length
	If length > maxLen Then maxLen = length
	
	Dim realLen As Int = RealLength(data)
	If realLen > realMax Then realMax = realLen
	If realLen < 1 Then Return
	
	Select data(0)
		Case Protocol.PKT_AUDIO
			cntAudio = cntAudio + 1
			If realLen < 3 Then Return
			Dim payload(realLen - 1) As Byte
			bc.ArrayCopy(data, 1, payload, 0, realLen - 1)
			player.SendDataPlayer(ADPCMCodec.Decode(payload))
			
		Case Protocol.PKT_VIDEO_JPEG, Protocol.PKT_VIDEO_TILE
			cntVideo = cntVideo + 1
			Dim d(realLen) As Byte
			bc.ArrayCopy(data, 0, d, 0, realLen)
			video.OnDatagram(d)
	End Select
End Sub

'Lunghezza reale del datagram dentro il buffer da 8192 byte.
Private Sub RealLength(data() As Byte) As Int
	Dim total As Int = data.Length
	Dim t As Int = Bit.And(data(0), 0xFF)
	Dim r As Int = 0
	If t = Protocol.PKT_AUDIO Then
		'1 byte tipo + 2 byte numero campioni + (campioni + 1) / 2 byte di ADPCM
		Dim n As Int = Bit.And(data(1), 0xFF) + Bit.ShiftLeft(Bit.And(data(2), 0xFF), 8)
		r = 3 + (n + 1) / 2
	Else If t = Protocol.PKT_VIDEO_JPEG Or t = Protocol.PKT_VIDEO_TILE Then
		Dim hdr As Int
		Dim idx As Int
		Dim cnt As Int
		If t = Protocol.PKT_VIDEO_JPEG Then
			hdr = Protocol.VIDEO_HEADER_SIZE
			idx = Bit.And(data(3), 0xFF)
			cnt = Bit.And(data(4), 0xFF)
		Else
			hdr = Protocol.TILE_HEADER_SIZE
			idx = Bit.And(data(5), 0xFF)
			cnt = Bit.And(data(6), 0xFF)
		End If
		If idx < cnt - 1 Then
			'frammento NON ultimo: tutti hanno la stessa lunghezza S, ma S dipende dal trasmettitore
			'(900? 1400?) e non si puo' dare per scontata: la si ricava dai pacchetti stessi.
			'Tolti gli zeri finali un frammento e' al piu' S byte e quasi sempre esattamente S:
			'S = massimo visto nella finestra corrente e in quella precedente (2 s ciascuna).
			Dim tl As Int = total
			Do While tl > hdr And data(tl - 1) = 0
				tl = tl - 1
			Loop
			If tl - hdr > fragCur Then fragCur = tl - hdr
			r = hdr + Max(fragCur, fragPrev)
			If r > total Then r = total
		Else
			'ultimo frammento: il JPEG finisce con FFD9, quindi l'ultimo byte diverso da zero e' il D9
			r = total
			Do While r > hdr And data(r - 1) = 0
				r = r - 1
			Loop
		End If
	Else
		Return 0
	End If
	If r > total Then r = total
	Return r
End Sub

Sub tmr_Tick
	'Diagnostica: i video dovrebbero avere lunghezza massima ~1415 byte (1400 + intestazione).
	'Se la lunghezza massima e' molto diversa (es. 8192, o 1024), Packet.Data non coincide con il datagram.
	Log($"RX rete (2 s): audio ${cntAudio}, video ${cntVideo}, buffer ${lastLen}, lunghezza vera massima ${realMax}"$)
	cntAudio = 0
	cntVideo = 0
	maxLen = 0
	realMax = 0
	fragPrev = fragCur
	fragCur = 0
	Dim st As String = video.Stats
	If st.Length > 0 Then Log(st)
End Sub

Public Sub Close
	running = False
	tmr.Enabled = False
	udp.Close
	player.StopAudioPlayer
End Sub