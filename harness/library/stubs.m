#import "../shared/redesigned-page-stubs.m"
#import "../album/motion-player-double.h"
#import "../shared/placeholder-artwork.m"
#import "../shared/no-music-spectrum.h"

// Shared/AlbumQueue/AlbumQueueMenu.x: a tapped album header ⋯ records its album for the menu; no menu here.
void SGAlbumQueueMarkSource(UIView *view) {}
// ContextMenu.x: the + opens its Create sheet as the system menu (harness/system-menu's `create` covers it); no menu here.
void SGRSystemMenuWatchCreate(UIView *button) {}
void SGRWatchLegacyLibraryCreateDropdown(UIView *button) {}
