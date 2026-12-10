B4i=true
Group=Default Group
ModulesStructureVersion=1
Type=Class
Version=10.31
@EndOfDesignText@
'Class - PlayDataAudio.bas (B4i, progetto RICEVITORE)
'Riproduce PCM 16 bit mono con AVAudioEngine + AVAudioPlayerNode (framework Apple, nessuna
'libreria esterna) tramite Objective-C inline.
'
'scheduleBuffer non e' bloccante, quindi su iOS non serve una coda con thread come su
'Android/PC. Resta il limite di latenza: se in coda ci sono piu' di ~300 ms di audio
'non ancora riprodotti, si azzera la coda e si riparte (la latenza non cresce nel tempo).
'
'Parametri audio da Protocol.bas: devono combaciare con il trasmettitore.
'Supporta solo MONO (Protocol.AUDIO_CHANNELS = 1).

Sub Class_Globals
	Private nativeMe As NativeObject
	Private bc As ByteConverter
End Sub

Public Sub Initialize
	nativeMe = Me
	nativeMe.RunMethod("initialaudio::", Array(Protocol.AUDIO_SAMPLE_RATE, Protocol.AUDIO_CHANNELS))
End Sub

Public Sub StartAudioPlayer
	nativeMe.RunMethod("startaudio", Null)
End Sub

Public Sub StopAudioPlayer
	nativeMe.RunMethod("stopaudio", Null)
End Sub

'I byte passano a Objective-C come stringa esadecimale: B4IArray non espone un accesso
'diretto ai byte (il compilatore rifiuta .data), e cosi' non servono i suoi dettagli interni.
Public Sub SendDataPlayer (data() As Byte)
	nativeMe.RunMethod("playaudio:", Array(bc.HexFromBytes(data)))
End Sub

#If OBJC
#import <AVFoundation/AVFoundation.h>

static AVAudioEngine *pda_engine;
static AVAudioPlayerNode *pda_player;
static AVAudioFormat *pda_fmt;
static int pda_channels = 1;
static double pda_rate = 22050;
static int pda_queued = 0;      // frame schedulati e non ancora riprodotti
static int pda_maxQueued = 0;
static int pda_gen = 0;         // cambia a ogni azzeramento della coda

static inline int pda_hexval(char c) {
	if (c >= '0' && c <= '9') return c - '0';
	if (c >= 'A' && c <= 'F') return c - 'A' + 10;
	if (c >= 'a' && c <= 'f') return c - 'a' + 10;
	return 0;
}

// Stringa esadecimale (da ByteConverter.HexFromBytes) -> NSData.
static NSData *pda_decodeHex(NSString *hex) {
	const char *s = [hex UTF8String];
	int n = (int)strlen(s) / 2;
	NSMutableData *d = [NSMutableData dataWithLength:(NSUInteger)n];
	uint8_t *out = (uint8_t *)[d mutableBytes];
	for (int i = 0; i < n; i++) out[i] = (uint8_t)((pda_hexval(s[2 * i]) << 4) | pda_hexval(s[2 * i + 1]));
	return d;
}

- (void) initialaudio:(NSNumber *)sampleRate :(NSNumber *)channels {
	pda_rate = [sampleRate doubleValue];
	pda_channels = [channels intValue];
	pda_maxQueued = (int)(pda_rate * 0.3);
	AVAudioSession *session = [AVAudioSession sharedInstance];
	[session setCategory:AVAudioSessionCategoryPlayback error:nil];
	[session setActive:YES error:nil];
	pda_engine = [[AVAudioEngine alloc] init];
	pda_player = [[AVAudioPlayerNode alloc] init];
	pda_fmt = [[AVAudioFormat alloc] initWithCommonFormat:AVAudioPCMFormatFloat32
	                                           sampleRate:pda_rate
	                                             channels:(AVAudioChannelCount)pda_channels
	                                          interleaved:NO];
	[pda_engine attachNode:pda_player];
	[pda_engine connect:pda_player to:pda_engine.mainMixerNode format:pda_fmt];
}

- (void) startaudio {
	NSError *err = nil;
	if (![pda_engine startAndReturnError:&err]) NSLog(@"AVAudioEngine: %@", err);
	[pda_player play];
}

- (void) playaudio:(NSString *)hex {
	if (pda_channels != 1) return;
	NSData *pcm = pda_decodeHex(hex);
	const uint8_t *p = (const uint8_t *)[pcm bytes];
	int frames = (int)([pcm length] / 2);
	if (frames <= 0) return;

	if (pda_queued > pda_maxQueued) {        // troppo audio in coda: azzera
		pda_gen++;
		[pda_player stop];
		pda_queued = 0;
		[pda_player play];
	}
	AVAudioPCMBuffer *buf = [[AVAudioPCMBuffer alloc] initWithPCMFormat:pda_fmt
	                                                      frameCapacity:(AVAudioFrameCount)frames];
	buf.frameLength = (AVAudioFrameCount)frames;
	float *out = buf.floatChannelData[0];
	const int16_t *in = (const int16_t *)p;  // little-endian, come l'ARM di iOS
	for (int i = 0; i < frames; i++) out[i] = in[i] / 32768.0f;

	int gen = pda_gen;
	__sync_fetch_and_add(&pda_queued, frames);
	[pda_player scheduleBuffer:buf completionHandler:^{
		if (gen == pda_gen) __sync_fetch_and_add(&pda_queued, -frames);
	}];
}

- (void) stopaudio {
	[pda_player stop];
	[pda_engine stop];
}
#End If