//  Unntak.m
//  Fonem

#import "Unntak.h"

NSString *_Nullable FonemFang(NS_NOESCAPE void (^blokk)(void)) {
  @try {
    blokk();
    return nil;
  } @catch (NSException *unntak) {
    return [NSString stringWithFormat:@"%@: %@", unntak.name, unntak.reason ?: @""];
  }
}
