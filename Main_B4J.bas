'Main.bas (B4J) -- ESEMPIO DI UTILIZZO di MediaReceiver
'
'Crea la ImageView via codice (nessun layout dal Designer necessario per provare
'subito). Se preferisci, puoi ovviamente sostituirla con una ImageView creata
'nel Designer: basta passare quella a receiver.Initialize(...).

#Region Project Attributes
	#MainFormWidth: 680
	#MainFormHeight: 540
#End Region

Sub Process_Globals
	Private receiver As MediaReceiver
	Private ImageView1 As ImageView
End Sub

Sub AppStart (Form1 As Form, Args() As String)
	MainForm = Form1
	MainForm.Title = "B4X Video/Audio Streaming - Ricevitore"
	MainForm.Show
	
	ImageView1.Initialize("")
	ImageView1.SetLayout(20, 20, 640, 480)  'video 160x120 ingrandito 4x
	MainForm.RootPane.AddNode(ImageView1)
	
	receiver.Initialize(ImageView1)
End Sub

Sub MainForm_Closed
	receiver.Close
	ExitApplication
End Sub
