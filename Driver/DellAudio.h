#ifndef DA_DRIVER_H
#define DA_DRIVER_H
#include <CoreAudio/AudioServerPlugIn.h>
#include "DriverLink.h"
enum { DA_PLUGIN = kAudioObjectPlugInObject, DA_DEVICE = 2, DA_STREAM = 3, DA_VOLUME = 4, DA_MUTE = 5 };
#define DA_UID "com.arloor.dellaudio.output"
#define DA_MODEL "com.arloor.dellaudio.stereo48"
#ifndef DA_NAME
#define DA_NAME "DellAudio"
#endif
__attribute__((visibility("default"))) void *DellAudio_Create(CFAllocatorRef, CFUUIDRef);
uint64_t da_epoch(void);
bool da_connect(Ring *, bool confirmed);
Ring *da_disconnect(void);
void da_publish(bool visible);
#endif
