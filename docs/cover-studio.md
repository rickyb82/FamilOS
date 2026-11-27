# Cover Studio

Optional FamilOS module for personal circular e-ink artwork. It adds a `/cover` desktop app and a native iOS companion under `ios/CoverStudio`. The installed iOS application retains the prototype bundle identifier so its selected artwork survives updates.

## Everyday use

1. Enable **Cover Studio** in Administration → Updates and apps. Enable it for the intended adult profile if that profile has an explicit app list.
2. Open Cover Studio → iPhone → Create pairing QR. In the iOS app choose Settings → Scan FamilOS QR. Each QR expires in five minutes and is consumed once.
3. Describe an image and select a style and generator. Alternatively attach a personal image and describe the changes and desired rendering. FLUX is the default. OpenAI runs only when manually selected or when local FLUX is confirmed unavailable and the profile allows cloud images. This also applies to reference-image edits; the result records the actual provider and any fallback reason.
4. Open the result in the iPhone gallery, adjust the white margin and select **Send to cover**. Keep the iPhone still until the cover acknowledges its final refresh command.

Generation runs on the server as a job, independently of the client screen. Requests carry an idempotency identifier and each profile has at most one active Cover Studio job. A server restart marks interrupted jobs visibly failed instead of silently billing a retry. Generated originals remain personal FileAssets in Documents, and the gallery references those same files. The iPhone retains only its current selection for offline NFC transmission.

## Image providers

The existing `generate_image` Emily tool and Cover Studio share `backend/app/tools/media.py`. Both use the configured image provider, apply the profile's permissions and image quota, and log successful usage. Supported choices are `openai`, `comfyui`, and `auto`. `auto` prefers configured local ComfyUI; the ComfyUI provider is tried first; the configurable `comfyui_fallback_openai` switch allows OpenAI only for confirmed local availability failures. Invalid prompts/workflows and ambiguous accepted jobs never trigger a duplicate cloud request. A profile that blocks cloud images also blocks fallback.

Configure **Administration → AI providers → Images · local FLUX and OpenAI**:

- `comfyui_url`: private HTTP/HTTPS address of the existing ComfyUI server.
- `comfyui_unet`: installed FLUX.2 Klein diffusion model filename.
- `comfyui_clip`: installed FLUX.2 text encoder filename, preserving case.
- `comfyui_vae`: installed matching VAE filename.
- `image_provider`: `comfyui` to make local FLUX the default for Emily and Cover Studio.
- `comfyui_fallback_openai`: enable OpenAI if FLUX is unavailable. This never changes the first-choice local provider.

The built-in workflow uses FLUX.2 Klein distilled inference, four Euler steps, Flux2Scheduler and stock nodes. Image editing adds LoadImage, ImageScaleToTotalPixels, VAEEncode and ReferenceLatent. Other model families require their own workflow; selecting an arbitrary diffusion model filename is insufficient.

The backend connects to the configured ComfyUI address. Mobile and browser clients cannot submit a remote URL or arbitrary workflow. Progress/output events are observed over WebSocket, with HTTP history fallback; only the submitted job's output is downloaded. Images are normalized to PNG without embedded workflow metadata. Reference photos are normalized with orientation correction and a maximum 1600-pixel side before local inference. Originals are not overwritten.

Protocol references: [official ComfyUI API example](https://github.com/Comfy-Org/ComfyUI/blob/master/script_examples/websockets_api_example.py), [official FLUX.2 Klein image-edit template](https://github.com/Comfy-Org/workflow_templates/blob/main/templates/image_flux2_klein_image_edit_9b_distilled.json).

## Native build and device scope

The owner-tested cover is **SN3G-31-V200**. Wire images are 400×400, 2 bits per pixel, with vertically ordered packed rows and valid LZO1X blocks. Studio and its framing editor display the source in RGB. Users can zoom, pan and rotate freely within a filled circular aperture, without an added white border. The technical pixel preview is available under Settings → NFC diagnostics.

The empirical print profile uses conversion anchors fitted to a reference transfer from the original app. Version 2 adds green-source compensation to reduce excess yellow and avoid red contamination in green garments; it leaves non-green source colours unchanged before error diffusion. This is not a manufacturer calibration or a guarantee of matching every photograph. Physical comparison of the revised green rendering remains required.

The private owner-specific `RecordedCoverTransfer.json` build resource holds the validated NFC transaction template, cover identifier and byte-exact reference. It is intentionally absent from this repository. Build the personalized app with `python3 generate_project.py --fixture /private/path/RecordedCoverTransfer.json`, then use Xcode with a Developer team and NFC provisioning. Generate the public project without `--fixture` before committing. An unconfigured public build cannot send NFC commands; it does not guess identifiers or device commands.

The first generated custom image, including 2025-byte image APDUs, was acknowledged by the physical cover; the owner confirmed the enlarged circular rendering. These observations do not imply support for other cover models.

## Identity and storage

Cover Studio credentials are independent of Home Pulse, browser sessions and provider API keys. Only hashes of pairing codes and revocable device tokens are stored in the private Cover Studio SQLite database. iOS stores its token in its own Keychain service. Every mobile request rechecks the profile and module permissions. Image and job lookups are scoped to their owner, even for administrators. Disabling the module preserves its gallery and associations.

Private captures, UIDs, device identifiers, provider keys, personal images and installation configurations must not be committed. The demonstration fox artwork is synthetic.
