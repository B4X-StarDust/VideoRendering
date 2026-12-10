B4i=true
Group=Default Group
ModulesStructureVersion=1
Type=Class
Version=10.31
@EndOfDesignText@
'Class - VideoRx.bas (B4i, progetto RICEVITORE)
'Gestisce TUTTO il video in ingresso, per entrambe le modalita' scelte dal Setup del trasmettitore:
'  - PKT_VIDEO_JPEG (4): frame intero, spezzato in frammenti -> riassemblato e mostrato.
'  - PKT_VIDEO_TILE (5): tessere -> ognuna riassemblata, decodificata e disegnata nella posizione
'    giusta di un'immagine "persistente"; le tessere non ricevute restano com'erano.
'Il ricevitore non ha impostazioni: dimensioni e tessere arrivano nell'intestazione dei pacchetti.
'
'Il lavoro e' in Objective-C inline (UIKit: UIImage, UIImageView; nessuna libreria esterna).
'Le tessere decodificate si accumulano e vengono disegnate tutte insieme ogni ~25 ms,
'cosi' non si ricostruisce l'immagine a ogni singola tessera.

Sub Class_Globals
	Private nativeMe As NativeObject
	Private bc As ByteConverter
End Sub

'Si puo' richiamare piu' volte: cambia solo la ImageView.
Public Sub Initialize(TargetImageView As ImageView)
	nativeMe = Me
	Dim noIv As NativeObject = TargetImageView
	nativeMe.RunMethod("initVideo:", Array(noIv))
End Sub

'Da chiamare con ogni datagram video (Packet.Data: contiene esattamente il datagram).
'I byte passano a Objective-C come stringa esadecimale: B4IArray non espone un accesso
'diretto ai byte (il compilatore rifiuta .data), e cosi' non servono i suoi dettagli interni.
Public Sub OnDatagram(data() As Byte)
	'Si passa anche la lunghezza vera: Objective-C verifica che la stringa esadecimale ne contenga
	'esattamente il doppio (controllo di HexFromBytes).
	nativeMe.RunMethod("onDatagram::", Array(bc.HexFromBytes(data), data.Length))
End Sub

'Statistiche dall'ultima chiamata (poi si azzerano). Stringa vuota se non e' arrivato nulla.
Public Sub Stats As String
	Return nativeMe.RunMethod("stats", Null).AsString
End Sub

#If OBJC
#import <UIKit/UIKit.h>

static UIImageView *vrx_iv;
static UIImage *vrx_canvas;
static NSMutableArray *vrx_pending;
static BOOL vrx_scheduled = NO;

// --- tessere ---
static int vrx_imgW = 0, vrx_imgH = 0, vrx_tileW = 0, vrx_tileH = 0, vrx_cols = 0, vrx_nTiles = 0;
static int *vrx_tFrame = NULL, *vrx_tCount = NULL, *vrx_tRecv = NULL;
static BOOL *vrx_tDone = NULL;
static NSMutableArray *vrx_tFrags;
// --- frame intero ---
static int vrx_curFrame = -1, vrx_fCount = 0, vrx_fRecv = 0;
static NSMutableArray *vrx_fFrags;
// --- statistiche ---
static int vrx_shown = 0, vrx_lost = 0, vrx_bad = 0;
static long vrx_bytes = 0;
// --- diagnostica integrita' ---
static int vrx_badJpeg = 0;          // JPEG riassemblato senza FFD8 all'inizio o senza FFD9 alla fine
static int vrx_hexBad = 0;           // stringa esadecimale di lunghezza diversa dal datagram
static int vrx_nlMin = 99999, vrx_nlMax = 0, vrx_nlCnt = 0;   // lunghezze dei frammenti NON ultimi
static int vrx_lastMin = 99999, vrx_lastMax = 0;              // lunghezze dei datagram video in totale
static NSString *vrx_firstBad = nil; // descrizione del primo problema della finestra

static inline int vrx_u16(const uint8_t *p) { return p[0] | (p[1] << 8); }

// Controlla che un JPEG riassemblato sia completo: inizia con FFD8 e finisce con FFD9.
// iOS decodifica volentieri anche i JPEG troncati (riempie di grigio il resto): senza questo
// controllo un frammento rovinato produce una tessera sballata invece di essere scartata.
static BOOL vrx_jpegOk(NSData *all, const char *what, int id, int fragCount) {
	const uint8_t *b = (const uint8_t *)[all bytes];
	NSUInteger n = [all length];
	if (n >= 4 && b[0] == 0xFF && b[1] == 0xD8 && b[n - 2] == 0xFF && b[n - 1] == 0xD9) return YES;
	vrx_badJpeg++;
	if (vrx_firstBad == nil && n >= 2)
		vrx_firstBad = [NSString stringWithFormat:@"%s %d: %d frammenti, %lu byte, inizio %02X%02X, fine %02X%02X",
		                what, id, fragCount, (unsigned long)n, b[0], b[1], b[n - 2], b[n - 1]];
	return NO;
}

static inline void vrx_noteLen(int len, BOOL isLast) {
	if (len < vrx_lastMin) vrx_lastMin = len;
	if (len > vrx_lastMax) vrx_lastMax = len;
	if (!isLast) {
		vrx_nlCnt++;
		if (len < vrx_nlMin) vrx_nlMin = len;
		if (len > vrx_nlMax) vrx_nlMax = len;
	}
}

static inline int vrx_hexval(char c) {
	if (c >= '0' && c <= '9') return c - '0';
	if (c >= 'A' && c <= 'F') return c - 'A' + 10;
	if (c >= 'a' && c <= 'f') return c - 'a' + 10;
	return 0;
}

// Stringa esadecimale (da ByteConverter.HexFromBytes) -> NSData.
static NSData *vrx_decodeHex(NSString *hex) {
	const char *s = [hex UTF8String];
	int n = (int)strlen(s) / 2;
	NSMutableData *d = [NSMutableData dataWithLength:(NSUInteger)n];
	uint8_t *out = (uint8_t *)[d mutableBytes];
	for (int i = 0; i < n; i++) out[i] = (uint8_t)((vrx_hexval(s[2 * i]) << 4) | vrx_hexval(s[2 * i + 1]));
	return d;
}

// Ricava la UIImageView sia se riceve gia' quella nativa, sia se riceve il wrapper di B4i.
static UIImageView *vrx_resolve(id v) {
	if ([v isKindOfClass:[UIImageView class]]) return (UIImageView *)v;
	if ([v respondsToSelector:@selector(object)]) {
		id o = [v valueForKey:@"object"];
		if ([o isKindOfClass:[UIImageView class]]) return (UIImageView *)o;
	}
	return nil;
}

// Disegna tutte le tessere in attesa sull'immagine persistente e la mostra.
static void vrx_flush(void) {
	if (vrx_pending.count == 0 || vrx_canvas == nil) return;
	UIGraphicsBeginImageContextWithOptions(CGSizeMake(vrx_imgW, vrx_imgH), YES, 1.0);
	[vrx_canvas drawAtPoint:CGPointZero];
	for (NSArray *t in vrx_pending) {
		UIImage *img = t[0];
		[img drawAtPoint:CGPointMake([t[1] intValue], [t[2] intValue])];
	}
	vrx_canvas = UIGraphicsGetImageFromCurrentImageContext();
	UIGraphicsEndImageContext();
	[vrx_pending removeAllObjects];
	vrx_iv.image = vrx_canvas;
}

static void vrx_scheduleFlush(void) {
	if (vrx_scheduled) return;
	vrx_scheduled = YES;
	dispatch_after(dispatch_time(DISPATCH_TIME_NOW, (int64_t)(25 * NSEC_PER_MSEC)),
	               dispatch_get_main_queue(), ^{
		vrx_scheduled = NO;
		vrx_flush();
	});
}

// ====================== FRAME INTERO ======================
// Intestazione 5 byte: tipo, frameId(2), indice frammento, numero frammenti.
static void vrx_showFrame(void) {
	NSMutableData *all = [NSMutableData data];
	for (int i = 0; i < vrx_fCount; i++) [all appendData:vrx_fFrags[i]];
	if (!vrx_jpegOk(all, "frame", vrx_curFrame, vrx_fCount)) return;
	UIImage *img = [UIImage imageWithData:all];
	if (img == nil) { vrx_bad++; return; }
	[vrx_pending removeAllObjects];      // le tessere in attesa sono superate dal frame intero
	vrx_iv.image = img;
	vrx_shown++;
	vrx_bytes += (long)all.length;
}

static void vrx_onJpegFragment(const uint8_t *d, int len) {
	if (len <= 5) return;
	int fid = vrx_u16(d + 1);
	int idx = d[3];
	int cnt = d[4];
	if (cnt == 0 || idx >= cnt) return;
	vrx_noteLen(len, idx == cnt - 1);
	if (fid != vrx_curFrame) {
		if (vrx_curFrame >= 0) {
			int diff = (fid - vrx_curFrame) & 0xFFFF;
			if (diff >= 32768) return;                  // frammento in ritardo di un frame piu' vecchio
			if (vrx_fRecv < vrx_fCount) vrx_lost++;     // il frame precedente non e' stato completato
		}
		vrx_curFrame = fid;
		vrx_fCount = cnt;
		vrx_fRecv = 0;
		for (int i = 0; i < 256; i++) vrx_fFrags[i] = [NSNull null];
	}
	if (cnt != vrx_fCount || vrx_fFrags[idx] != [NSNull null]) return;
	vrx_fFrags[idx] = [NSData dataWithBytes:d + 5 length:len - 5];
	vrx_fRecv++;
	if (vrx_fRecv == vrx_fCount) vrx_showFrame();
}

// ====================== TESSERE ======================
// Intestazione 15 byte: tipo, frameId(2), tessera(2), frammento, n.frammenti,
// larghezza img(2), altezza img(2), larghezza tessera(2), altezza tessera(2).
static void vrx_relayout(int iw, int ih, int tw, int th) {
	vrx_imgW = iw; vrx_imgH = ih; vrx_tileW = tw; vrx_tileH = th;
	vrx_cols = (iw + tw - 1) / tw;
	int rows = (ih + th - 1) / th;
	vrx_nTiles = vrx_cols * rows;
	free(vrx_tFrame); free(vrx_tCount); free(vrx_tRecv); free(vrx_tDone);
	vrx_tFrame = malloc(vrx_nTiles * sizeof(int));
	vrx_tCount = malloc(vrx_nTiles * sizeof(int));
	vrx_tRecv = malloc(vrx_nTiles * sizeof(int));
	vrx_tDone = malloc(vrx_nTiles * sizeof(BOOL));
	vrx_tFrags = [NSMutableArray arrayWithCapacity:vrx_nTiles];
	for (int i = 0; i < vrx_nTiles; i++) {
		vrx_tFrame[i] = -1; vrx_tCount[i] = 0; vrx_tRecv[i] = 0; vrx_tDone[i] = NO;
		[vrx_tFrags addObject:[NSNull null]];
	}
	UIGraphicsBeginImageContextWithOptions(CGSizeMake(iw, ih), YES, 1.0);
	[[UIColor blackColor] setFill];
	UIRectFill(CGRectMake(0, 0, iw, ih));
	vrx_canvas = UIGraphicsGetImageFromCurrentImageContext();
	UIGraphicsEndImageContext();
	[vrx_pending removeAllObjects];
}

static void vrx_drawTile(int tile) {
	NSMutableData *all = [NSMutableData data];
	for (NSData *chunk in vrx_tFrags[tile]) [all appendData:chunk];
	if (!vrx_jpegOk(all, "tessera", tile, (int)[vrx_tFrags[tile] count])) return;
	UIImage *img = [UIImage imageWithData:all];
	if (img == nil) { vrx_bad++; return; }
	int x = (tile % vrx_cols) * vrx_tileW;
	int y = (tile / vrx_cols) * vrx_tileH;
	[vrx_pending addObject:@[img, @(x), @(y)]];
	vrx_shown++;
	vrx_bytes += (long)all.length;
	vrx_scheduleFlush();
}

static void vrx_onTileFragment(const uint8_t *d, int len) {
	if (len < 16) return;                                // intestazione 15 byte + almeno 1 di dati
	int frameId = vrx_u16(d + 1);
	int tile = vrx_u16(d + 3);
	int fi = d[5];
	int fc = d[6];
	int iw = vrx_u16(d + 7), ih = vrx_u16(d + 9);
	int tw = vrx_u16(d + 11), th = vrx_u16(d + 13);
	if (fc == 0 || fi >= fc || iw <= 0 || ih <= 0 || tw <= 0 || th <= 0) return;
	vrx_noteLen(len, fi == fc - 1);
	if (iw != vrx_imgW || ih != vrx_imgH || tw != vrx_tileW || th != vrx_tileH) vrx_relayout(iw, ih, tw, th);
	if (tile >= vrx_nTiles) return;

	if (vrx_tFrame[tile] != frameId) {
		if (vrx_tFrame[tile] >= 0) {
			int diff = (frameId - vrx_tFrame[tile]) & 0xFFFF;
			if (diff >= 32768) return;
			if (!vrx_tDone[tile]) vrx_lost++;
		}
		vrx_tFrame[tile] = frameId;
		vrx_tCount[tile] = fc;
		vrx_tRecv[tile] = 0;
		vrx_tDone[tile] = NO;
		NSMutableArray *a = [NSMutableArray arrayWithCapacity:fc];
		for (int i = 0; i < fc; i++) [a addObject:[NSNull null]];
		vrx_tFrags[tile] = a;
	}
	if (vrx_tDone[tile] || fc != vrx_tCount[tile]) return;
	NSMutableArray *frags = vrx_tFrags[tile];
	if (frags[fi] != [NSNull null]) return;
	frags[fi] = [NSData dataWithBytes:d + 15 length:len - 15];
	vrx_tRecv[tile]++;
	if (vrx_tRecv[tile] == vrx_tCount[tile]) {
		vrx_tDone[tile] = YES;
		vrx_drawTile(tile);
		vrx_tFrags[tile] = (id)[NSNull null];
	}
}

// ====================== punti di ingresso (chiamati da B4X) ======================
- (void) initVideo:(id)view {
	vrx_iv = vrx_resolve(view);
	vrx_iv.contentMode = UIViewContentModeScaleAspectFit;        // mantiene le proporzioni
	[UIApplication sharedApplication].idleTimerDisabled = YES;   // schermo sempre acceso
	if (vrx_pending == nil) vrx_pending = [NSMutableArray array];
	if (vrx_fFrags == nil) {
		vrx_fFrags = [NSMutableArray arrayWithCapacity:256];
		for (int i = 0; i < 256; i++) [vrx_fFrags addObject:[NSNull null]];
	}
}

- (void) onDatagram:(NSString *)hex :(NSNumber *)expectedLen {
	if (vrx_iv == nil) return;
	NSData *nd = vrx_decodeHex(hex);
	const uint8_t *d = (const uint8_t *)[nd bytes];
	int len = (int)[nd length];
	if (len < 1) return;
	if (len != [expectedLen intValue]) { vrx_hexBad++; return; }   // HexFromBytes non ha dato 2 caratteri per byte
	if (d[0] == 4) vrx_onJpegFragment(d, len);          // PKT_VIDEO_JPEG
	else if (d[0] == 5) vrx_onTileFragment(d, len);     // PKT_VIDEO_TILE
}

- (NSString *) stats {
	if (vrx_shown == 0 && vrx_lost == 0 && vrx_bad == 0 && vrx_badJpeg == 0 && vrx_hexBad == 0 && vrx_lastMax == 0) return @"";
	int lastMin = (vrx_lastMin == 99999) ? 0 : vrx_lastMin;
	int nlMin = (vrx_nlMin == 99999) ? 0 : vrx_nlMin;
	NSMutableString *s = [NSMutableString string];
	[s appendFormat:@"RX video (ultimi 2 s): mostrati %d, persi %d, non validi %d, JPEG incompleti %d, hex errati %d, %ld KB",
	    vrx_shown, vrx_lost, vrx_bad, vrx_badJpeg, vrx_hexBad, vrx_bytes / 1024];
	[s appendFormat:@"\nRX lunghezze datagram video: min %d, max %d | frammenti NON ultimi (%d): min %d, max %d",
	    lastMin, vrx_lastMax, vrx_nlCnt, nlMin, vrx_nlMax];
	if (vrx_nlCnt > 0 && vrx_nlMin != vrx_nlMax) {
		[s appendString:@"  <-- LUNGHEZZE DIVERSE: datagram troncati?"];
	}
	if (vrx_firstBad != nil) {
		[s appendString:@"\nRX primo JPEG incompleto: "];
		[s appendString:vrx_firstBad];
	}
	vrx_shown = 0; vrx_lost = 0; vrx_bad = 0; vrx_bytes = 0;
	vrx_badJpeg = 0; vrx_hexBad = 0; vrx_nlMin = 99999; vrx_nlMax = 0; vrx_nlCnt = 0;
	vrx_lastMin = 99999; vrx_lastMax = 0; vrx_firstBad = nil;
	return s;
}
#End If