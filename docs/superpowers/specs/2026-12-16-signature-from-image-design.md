# Signature from an image (2026-12-16)

A user asked to upload a picture of their signature instead of drawing it. Owner's decisions: all three apps,
background removed automatically with a switch to keep the original.

## Behaviour (all platforms)

- The signature sheet (and the Initials sheet, and Settings › Signatures / Initials) gets **Choose Image** next to
  the existing "New signature" / pad. When nothing is saved yet (the sheet opens straight on the pad), the pad screen
  shows it too, so it is always one tap away.
- Picking an image opens a **preview** screen:
  - the cleaned image on a light checkerboard (so transparency is visible), on white in dark mode too
  - **Remove background** switch, on by default
  - **Save for next time** (on by default; hidden in Settings, where saving is the point)
  - primary button **Use signature / Use initials** (Settings: **Save signature / Save initials**)
  - Cancel / back returns without saving
- The result is a PNG and goes through the **same store and the same placement** as a drawn signature. Nothing in
  placing, saving into the PDF, or the stored format changes.
- An image that cannot be read shows a one-line error ("This image could not be opened.") and stays on the sheet.
- After cleanup, if nothing is left (blank or all-white image), show "No signature found in this image. Turn off
  Remove background to use it as is." and disable the Use button.

## Pickers (no new permissions)

- iOS: `PhotosPicker` (images only) and a Files `fileImporter` for `.image`. No Info.plist key; no pre-permission
  screen (global rule 13).
- Android: `PickVisualMedia.ImageOnly` (system photo picker, falls back to the documents UI below Android 11 through
  the AndroidX contract). No manifest permission.
- Desktop: main-process open dialog filtered to PNG, JPEG, WebP (reuse the existing `pickImages` bridge if it fits;
  one image only).

## Processing (same steps everywhere, so results match)

1. Decode, honour EXIF orientation (iOS `UIImage` draw, Android `ImageDecoder`/`ExifInterface`, desktop
   `createImageBitmap(..., { imageOrientation: 'from-image' })`).
2. Downscale so the longer side is at most **1600 px** (never upscale).
3. If **Remove background** is on:
   - First every pixel is laid on white: `channel = channel * alpha + 255 * (1 - alpha)`, and the result is opaque. So a
     see-through background counts as white paper (2026-12-29; before, it counted as black).
   - Paper level: the 90th percentile of luminance (`0.299 R + 0.587 G + 0.114 B`) over all pixels, so shading and
     a grey photo of white paper still count as paper. Clamp to at least 140 (very dark images: treat as already clean).
   - For each pixel: `darkness = paper - luminance`. Alpha = 0 when `darkness <= 18`, 255 when `darkness >= 60`,
     linear in between (soft edges). Then a final alpha **below 32 becomes 0**
     (drops faint shading from uneven light; owner's decision 2026-12-16).
   - Colour of kept pixels: keep the pixel's hue but undo the paper tint: `c' = clamp(c * 255 / paper)` per channel,
     so blue ink stays blue and grey paper does not leave a grey halo.
   - Paper level, exactly: 256-bin histogram of `round(luminance)`; paper = the smallest level whose cumulative count
     reaches `ceil(0.9 * pixelCount)`; then clamp to >= 140.
   - Off: trim only fully transparent borders (alpha > 0, no margin).
4. Trim to pixels with alpha > 8, plus a 6 px margin. Off: trim only fully transparent borders (a PNG that already has
   a transparent background), keep everything else as is.
5. Encode PNG.

Implement it as one pure function per platform over an RGBA buffer (`removeBackground(rgba, w, h) -> rgba` plus
`trim`), so it can be unit-tested without UI.

## Tests

- Pure function: white paper with black stroke → stroke opaque, paper alpha 0; grey paper (luminance ~200) with blue
  ink → paper transparent, ink stays blue (b > r); a transparent PNG passes through unchanged when off; an all-white
  image → empty result; trim margin and bounds.
- Store round trip: a processed image saved and listed like a drawn one (existing store tests cover the rest).
- UI: the button exists in the sheet (desktop self-test drives it with a generated image; Android a Compose test if
  the existing suite does UI tests, otherwise the function tests only; iOS Swift Testing for the function).

## Out of scope

Manual crop/rotate, ink recolouring, camera capture inside the sheet, perspective correction.
