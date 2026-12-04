#import "ObservationWorker.h"

// The reader is valid only inside the screenshot worker loop. A nil reader still permits captures.
typedef NSDictionary *(^ASInputStateReader)(void);
void ASWithInputStateReader(NSString *device, ASNativeChannel *deviceInfo, NSMutableDictionary *cleanup,
                            void (^run)(ASInputStateReader reader));
