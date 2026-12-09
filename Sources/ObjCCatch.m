//  ObjCCatch.m
//  Fonem

#import "ObjCCatch.h"

NSString *_Nullable FonemCatch(NS_NOESCAPE void (^blokk)(void)) {
  @try {
    blokk();
    return nil;
  } @catch (NSException *unntak) {
    return [NSString stringWithFormat:@"%@: %@", unntak.name, unntak.reason ?: @""];
  }
}
