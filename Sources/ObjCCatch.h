//  ObjCCatch.h
//  Fonem
//
//  AVAudioEngine melder noen feil som Objective-C-unntak (for eksempel når Macen ikke har
//  noen mikrofon). Swift kan ikke fange dem, så hele appen stopper. Denne lille broen
//  fanger unntaket og gir det tilbake som tekst.

#import <Foundation/Foundation.h>

NS_ASSUME_NONNULL_BEGIN

/// Kjører blokken. Gir nil når alt gikk bra, ellers teksten i unntaket.
NSString *_Nullable FonemCatch(NS_NOESCAPE void (^blokk)(void));

NS_ASSUME_NONNULL_END
