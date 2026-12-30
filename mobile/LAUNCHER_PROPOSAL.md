# RustCraft launcher design and verification plan

![Proposed Home and Library screens with example data](Launcher-concept.png)

Build 23 implements this layout. The image is a design reference with sample data. On-device measurements are pending.

## Home

Use a solid charcoal background, a small static landscape and the existing orange cube. Keep the primary action in a fixed location as it changes from Prepare Resources to progress, Reopen App and Start Game. Only Start Game enters landscape. Keep Controls immediately below it. Show the current graphics preset and touch mode. When overrides are off, show “Managed by Horizon”.

## Navigation and Library

Keep Home, Library, Worlds, Servers and Settings labeled at all times. Put Performance under Settings and link directly from the Home graphics row. Keep the player profile at the top right. On small screens use a scrollable body, a fixed tab bar and controls at least 44 points high.

Each Library row opens installed content. Its separate Import button opens just the relevant file choices. Show the active file, progress and a summary of failures with a retry action. Keep the batch in the shared store when switching tabs. Block starting the game during installation. Show Installed and Enabled separately only when Horizon can confirm activation.

## Resource use and validation

- Replace full-screen art, live material blur and wide shadows with opaque surfaces and small bundled artwork. Avoid idle animation.
- Draw Home immediately from saved state. Validate the resource manifest before launch. Load lists off the main thread on first visit and invalidate only changed categories. Decode thumbnails at display size with a bounded cache.
- Keep one archive open at a time. Update progress on file changes. Sample device or frame statistics only while their views are visible.
- Compare against Build 22 on the same iPhone with the same packs. Measure time to responsive Home, idle CPU, memory footprint, first Library open and peak memory importing ten ZIPs. Compare five cold launches per build. Check portrait, landscape, large text and VoiceOver. Report measurements before claiming an improvement.
