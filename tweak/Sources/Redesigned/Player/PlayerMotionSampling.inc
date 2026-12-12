CGFloat SGRPlayerClipDim(CGFloat luminance, BOOL contrast, BOOL lyrics) {
    // White is 1, so (1 + 0.05) / (L + 0.05) >= ratio puts the clip's luminance at `most` or under.
    CGFloat ratio = contrast ? 7 : 4.5, most = 1.05 / ratio - 0.05;
    // A black layer scales the clip's encoded values, which Core Animation blends, so its linear luminance
    // goes down by about the 2.2nd power of what the layer leaves.
    CGFloat dim = luminance > most ? 1 - pow(most / luminance, 1 / 2.2) : 0;
    dim = MIN(MAX(dim, kDimLeast), kDimMost);
    return lyrics ? dim + kDimLyrics : dim;
}

// Each pixel's linear luminance, of the image drawn 16 points square, onto `into` as floats.
static void addLuminances(CGImageRef image, NSMutableData *into) {
    if (!image) return;
    enum { kSide = 16 };
    uint8_t pixels[kSide * kSide * 4];
    CGColorSpaceRef space = CGColorSpaceCreateWithName(kCGColorSpaceSRGB);
    CGContextRef context = CGBitmapContextCreate(pixels, kSide, kSide, 8, kSide * 4, space, (CGBitmapInfo)kCGImageAlphaNoneSkipLast);
    CGColorSpaceRelease(space);
    if (!context) return;
    CGContextDrawImage(context, CGRectMake(0, 0, kSide, kSide), image);
    CGContextRelease(context);
    for (int i = 0; i < kSide * kSide; i++) {
        float linear[3];
        for (int c = 0; c < 3; c++) {
            float v = pixels[i * 4 + c] / 255.0f;
            linear[c] = v <= 0.04045f ? v / 12.92f : powf((v + 0.055f) / 1.055f, 2.4f);
        }
        float luminance = 0.2126f * linear[0] + 0.7152f * linear[1] + 0.0722f * linear[2];
        [into appendBytes:&luminance length:sizeof luminance];
    }
}

// The 75th percentile of the luminances: the bright end the text has to stand out against, past a few
// highlights.
static CGFloat brightEnd(NSData *luminances) {
    NSUInteger count = luminances.length / sizeof(float);
    if (!count) return 0;
    NSMutableData *sorted = [luminances mutableCopy];
    qsort_b(sorted.mutableBytes, count, sizeof(float), ^int(const void *a, const void *b) {
        float x = *(const float *)a, y = *(const float *)b;
        return x < y ? -1 : x > y;
    });
    return ((const float *)sorted.bytes)[(count - 1) * 3 / 4];
}

CGFloat SGRPlayerImageBrightEnd(CGImageRef image) {
    NSMutableData *luminances = [NSMutableData data];
    addLuminances(image, luminances);
    return brightEnd(luminances);
}

// The foot's colors from left to right (kFootSamples), each the mean of its share of the poster's last rows
// (kFootRows), drawn 16 pixels wide.
enum { kStripWide = 16 };
// The poster's last rows (kFootRows), drawn kStripWide pixels wide and one tall: RGBX bytes.
static void lastRows(CGImageRef poster, uint8_t pixels[kStripWide * 4]) {
    size_t height = CGImageGetHeight(poster), rows = MAX(1, (size_t)(height * kFootRows));
    CGImageRef strip = CGImageCreateWithImageInRect(poster, CGRectMake(0, height - rows, CGImageGetWidth(poster), rows));
    CGColorSpaceRef space = CGColorSpaceCreateWithName(kCGColorSpaceSRGB);
    CGContextRef context = CGBitmapContextCreate(pixels, kStripWide, 1, 8, kStripWide * 4, space, (CGBitmapInfo)kCGImageAlphaNoneSkipLast);
    CGColorSpaceRelease(space);
    CGContextSetInterpolationQuality(context, kCGInterpolationHigh);
    CGContextDrawImage(context, CGRectMake(0, 0, kStripWide, 1), strip);
    CGContextRelease(context);
    CGImageRelease(strip);
}

static NSArray *footColors(CGImageRef poster) {
    enum { kWide = kStripWide };
    uint8_t pixels[kWide * 4] = {0};
    lastRows(poster, pixels);
    const size_t per = kWide / kFootSamples;
    NSMutableArray *colors = [NSMutableArray arrayWithCapacity:kFootSamples];
    for (size_t s = 0; s < kFootSamples; s++) {
        CGFloat sum[3] = {0};
        for (size_t i = s * per; i < (s + 1) * per; i++) {
            for (int c = 0; c < 3; c++) sum[c] += pixels[i * 4 + c];
        }
        [colors addObject:(__bridge id)[UIColor colorWithRed:sum[0] / (per * 255.0) green:sum[1] / (per * 255.0)
                                                       blue:sum[2] / (per * 255.0) alpha:1].CGColor];
    }
    return colors;
}

// The foot's colors as kVeilSamples floats per channel, left to right (0 to 1).
static NSData *veilRow(CGImageRef poster) {
    uint8_t pixels[kStripWide * 4] = {0};
    lastRows(poster, pixels);
    float colors[kVeilSamples * 3];
    for (int i = 0; i < kVeilSamples; i++) {
        for (int c = 0; c < 3; c++) colors[i * 3 + c] = pixels[i * 4 + c] / 255.0f;
    }
    return [NSData dataWithBytes:colors length:sizeof colors];
}

// The foot gradient's colors from the row of kVeilSamples: the mean of each group, as footColors takes them.
static NSArray *footColorsOf(NSData *rowData) {
    const float *row = rowData.bytes;
    const size_t per = kVeilSamples / kFootSamples;
    NSMutableArray *colors = [NSMutableArray arrayWithCapacity:kFootSamples];
    for (size_t s = 0; s < kFootSamples; s++) {
        CGFloat sum[3] = {0};
        for (size_t i = s * per; i < (s + 1) * per; i++) {
            for (int c = 0; c < 3; c++) sum[c] += row[i * 3 + c];
        }
        [colors addObject:(__bridge id)[UIColor colorWithRed:sum[0] / per green:sum[1] / per blue:sum[2] / per alpha:1].CGColor];
    }
    return colors;
}

// The colors of a clip frame's last rows (kFootRows of its height), kVeilSamples across, as floats; NO for a frame that
// is not BGRA or cannot be read.
static BOOL liveRow(CVPixelBufferRef buffer, float out[kVeilSamples * 3]) {
    if (CVPixelBufferGetPixelFormatType(buffer) != kCVPixelFormatType_32BGRA) return NO;
    if (CVPixelBufferLockBaseAddress(buffer, kCVPixelBufferLock_ReadOnly) != kCVReturnSuccess) return NO;
    const uint8_t *base = CVPixelBufferGetBaseAddress(buffer);
    size_t width = CVPixelBufferGetWidth(buffer), height = CVPixelBufferGetHeight(buffer), stride = CVPixelBufferGetBytesPerRow(buffer);
    BOOL ok = base && width >= kVeilSamples && height > 0;
    if (ok) {
        size_t rows = MAX(1, (size_t)(height * kFootRows)), first = height - rows;
        size_t stepY = MAX(1, rows / kFootRowSamples), stepX = MAX(1, width / (kVeilSamples * 8));
        for (size_t j = 0; j < kVeilSamples; j++) {
            size_t from = j * width / kVeilSamples, to = (j + 1) * width / kVeilSamples;
            double sum[3] = {0};
            size_t count = 0;
            for (size_t y = first; y < height; y += stepY) {
                const uint8_t *line = base + y * stride;
                for (size_t x = from; x < to; x += stepX) {
                    const uint8_t *pixel = line + x * 4;
                    sum[0] += pixel[2];
                    sum[1] += pixel[1];
                    sum[2] += pixel[0];
                    count++;
                }
            }
            for (int c = 0; c < 3; c++) out[j * 3 + c] = count ? (float)(sum[c] / (count * 255.0)) : 0;
        }
    }
    CVPixelBufferUnlockBaseAddress(buffer, kCVPixelBufferLock_ReadOnly);
    return ok;
}

static CGFloat smoothStep(CGFloat from, CGFloat to, CGFloat at) {
    CGFloat u = MIN(1, MAX(0, (at - from) / (to - from)));
    return u * u * (3 - 2 * u);
}

// `row` smoothed along its width by a Gaussian of `sigma` (a share of the width), at column `u` (0 to 1), each end
// averaging only what is there.
static void smoothedAt(const float *row, CGFloat sigma, CGFloat u, CGFloat out[3]) {
    CGFloat sum[3] = {0}, weights = 0;
    for (int j = 0; j < kVeilSamples; j++) {
        CGFloat x = (j + 0.5) / kVeilSamples, w = exp(-0.5 * pow((u - x) / sigma, 2));
        weights += w;
        for (int c = 0; c < 3; c++) sum[c] += w * row[j * 3 + c];
    }
    for (int c = 0; c < 3; c++) out[c] = sum[c] / weights;
}

// The veil's picture for a view `width` wide and `total` tall whose cover ends at `bottom`, drawn from `seam` down: its
// rows run from the seam to the foot of the view. Premultiplied, so the top rows, where it comes in over the clip's
// dissolve, are clear. The caller releases it.
// What the dim and the deepening over the veil leave of it (veilShade), as SGRPlayerMotionView's layout and dim set them:
// their opacities, where their ramp down the lower half starts and ends, and whether the dim is whole at every stop
// (the lyrics).
typedef struct {
    CGFloat dim, deepen, rampFrom, rampTo;
    BOOL wholeDim;
} SGRVeilShade;

// The share of a row at `y` the dim and the deepening leave: each is black along kDimEase from rampFrom to rampTo.
static CGFloat veilShade(SGRVeilShade shade, CGFloat y) {
    CGFloat span = MAX(1, shade.rampTo - shade.rampFrom), r = pow(MIN(1, MAX(0, (y - shade.rampFrom) / span)), kDimEase);
    return (1 - shade.dim * (shade.wholeDim ? 1 : r)) * (1 - shade.deepen * r);
}

static CGImageRef veilImage(NSData *rowData, CGFloat seam, CGFloat bottom, CGFloat total, SGRVeilShade shade) {
    const float *row = rowData.bytes;
    CGFloat mean[3] = {0}, weights = 0;
    for (int j = 0; j < kVeilSamples; j++) {
        CGFloat w = kVeilMeanFloor + 0.299 * row[j * 3] + 0.587 * row[j * 3 + 1] + 0.114 * row[j * 3 + 2];
        weights += w;
        for (int c = 0; c < 3; c++) mean[c] += w * row[j * 3 + c];
    }
    for (int c = 0; c < 3; c++) mean[c] /= weights;
    CGFloat edgeShade = veilShade(shade, bottom), run = MAX(1, MIN(total, shade.rampTo) - bottom);
    uint8_t *pixels = calloc(kVeilColumns * kVeilRows * 4, 1);
    // Each column's two colors, the near and the far, once for every row.
    CGFloat narrowAt[kVeilColumns][3], farAt[kVeilColumns][3];
    for (int k = 0; k < kVeilColumns; k++) {
        CGFloat u = (k + 0.5) / kVeilColumns, wide[3];
        smoothedAt(row, kVeilNear, u, narrowAt[k]);
        smoothedAt(row, kVeilWide, u, wide);
        for (int c = 0; c < 3; c++) farAt[k][c] = wide[c] * (1 - kVeilMean) + mean[c] * kVeilMean;
    }
    // Where the line ends: from the luma at the cover's edge as it is seen (kVeilFootShare).
    CGFloat edgeLuma = 0;
    for (int k = 0; k < kVeilColumns; k++) edgeLuma += 0.299 * narrowAt[k][0] + 0.587 * narrowAt[k][1] + 0.114 * narrowAt[k][2];
    edgeLuma = edgeLuma / kVeilColumns * edgeShade;
    CGFloat floorLuma = MIN(kVeilFootLuma, kVeilDarkLift * edgeLuma);
    CGFloat footLuma = pow(pow(kVeilFootShare * edgeLuma, kVeilFootSoft) + pow(floorLuma, kVeilFootSoft), 1 / kVeilFootSoft);
    for (int r = 0; r < kVeilRows; r++) {
        CGFloat y = seam + (r + 0.5) / kVeilRows * (total - seam), d = MAX(0, y - bottom);
        CGFloat across = smoothStep(kVeilCrossFrom, kVeilCrossTo, d);
        CGFloat enter = bottom > seam ? smoothStep(seam, bottom, y) : 1;
        // The row's colors, and their mean luma: one gain for the whole row keeps its columns' light and dark.
        CGFloat colors[kVeilColumns][3], luma = 0;
        for (int k = 0; k < kVeilColumns; k++) {
            for (int c = 0; c < 3; c++) colors[k][c] = narrowAt[k][c] * (1 - across) + farAt[k][c] * across;
            luma += 0.299 * colors[k][0] + 0.587 * colors[k][1] + 0.114 * colors[k][2];
        }
        luma = MAX(0.01, luma / kVeilColumns);
        // The straight line from what shows at the cover's edge to the foot's luma, as seen through the dim and the
        // deepening at this row.
        CGFloat along = MIN(1, d / run), seen = luma * edgeShade * (1 - along) + footLuma * along;
        CGFloat gain = MIN(kVeilGainMost, MAX(kVeilGainLeast, seen / (luma * MAX(0.05, veilShade(shade, y)))));
        for (int k = 0; k < kVeilColumns; k++) {
            uint8_t *pixel = pixels + (r * kVeilColumns + k) * 4;
            for (int c = 0; c < 3; c++) {
                CGFloat color = colors[k][c] * gain;
                pixel[c] = (uint8_t)lrint(MIN(1, MAX(0, color * enter)) * 255);
            }
            pixel[3] = (uint8_t)lrint(enter * 255);
        }
    }
    CGColorSpaceRef space = CGColorSpaceCreateWithName(kCGColorSpaceSRGB);
    CGContextRef context = CGBitmapContextCreate(pixels, kVeilColumns, kVeilRows, 8, kVeilColumns * 4, space,
                                                 kCGBitmapByteOrder32Big | kCGImageAlphaPremultipliedLast);
    CGColorSpaceRelease(space);
    CGImageRef image = CGBitmapContextCreateImage(context);
    CGContextRelease(context);
    free(pixels);
    return image;
}
