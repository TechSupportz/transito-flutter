# Interactive MRT map

V1 design for implementation review.

## Agreed scope

- Keep the existing Search tab. Its MRT Map button switches between the street map and the rail schematic in place.
- Support station selection, line highlighting and planning a [Rail Journey](../../GLOSSARY.md) between two stations. Highlight the journey on the map and explain where to change trains.
- Defer station search, changes to street search results and search-based journey entry to a later design round. Keep the existing street search intact. The map interactions below must work without a new search service.
- Cover the full operational MRT and LRT network, including the airport branch, Circle Line Stage 6 and all three LRT systems. Keep future stations separate from operational journeys.
- Make the map and journey planner usable underground without connectivity. Allow routine network and layout changes to reach installed apps without an app release.
- Keep map updates easy to prepare from revised artwork.

## Switching maps

- Start on the street map at cold launch. Resuming the app or returning to Search preserves the active map. Keep the tab bar visible. The same button alternates between **MRT Map** and **Street Map**, changing its icon in place. Remove the Search tab double-tap shortcut.
- Preserve each map’s camera, zoom, selection and sheet position during the session, including the street search query and pin and any active rail journey.
- Keep the schematic underneath an opaque street map. Over 250 ms, enlarge and fade the street layer while bringing the schematic from 0.95 scale to full size. Keep shared controls fixed. Use Flutter’s Cubic(0.23, 1, 0.32, 1) toward either target. Reverse from the current visual state if tapped again.
- In MRT mode the location action on both platforms centres on the nearest station and briefly highlights it. Offer it as an origin during planning without overwriting the rider’s choice.
- While Search is active, Android Back dismisses keyboard or search, collapses expanded details, closes a temporary station view back to its journey, clears a selection or journey, then returns to the street map before normal app back behaviour resumes. Apply the first relevant action per press. Keep PopScope.canPop in sync for predictive back.
- Update the quick-start tour to advance on the in-place switch and explain station taps. Remove its dependency on a pushed MRT route.
- Hide street search and the compass in MRT mode. Keep the toggle and location action reachable. Reserve space above the iOS Liquid Glass bar for the panel. Place the Material location button above the compact panel and hide it when expanded.
- Pass Search tab activity to the map. Inactive tabs must never intercept Back. Test switching to Nearby or Favourites while a journey is open.

## Exploring the map

- Open immediately using a recent cached position when authorised, centred on the nearest operational station. Otherwise start in central Singapore. Never wait for a GPS fix or prompt for permission on entry.
- Mark any depicted unopened stations as unavailable and disable journey actions for them. Keep badge text and active routes legible in both themes with contrast-adjusted shades and outlines. Retain recognisable line hues.
- Keep the official geometry and line colours. Leave station codes off the map; show them in station details. Use Transito typography, spacing, markers and motion in both themes.
- Draw stops as ringed dots in their line colour and interchanges as level pills split into their lines' colours, left to right as printed, spanning where each line meets the station; track that stops short runs into the pill. As printed, keep a transfer inside the paid area as one pill; only a tap-out transfer splits into a pill per side, joined by a dashed walk. Lift the selection and a journey's ends instead of glowing them: the same marker, larger, on a white rim with a shadow, with green or red around the ends. Lift a journey's transfers slightly, and fade the lines a journey or highlighted line doesn't ride, even inside an interchange's pill. At overview scale, show major names; reveal other names at medium and close zoom. Draw lines exactly as the artwork's strokes, cut at the point nearest each station and never bent toward a badge, in the artwork's print colours. Limit zooming out so the network stays a little wider than the screen. Hang names beside their marker on the artwork's side and line breaks, then try the other sides and corners, preferring places that cross no track. Hide lower-priority names that collide or would cross track. Prefer the nearest station within the screen-space touch target and offer a way to edit either endpoint after a mistaken tap.
- Give station taps priority over lines. Pan only as far as needed to keep the selected station visible above the panel. Zoom in only if the station is hard to see at the current scale.
- Follow the [bus route map](route-map-ui.md) floating panel pattern with dragging, snapping and tap-to-expand. Show the name, code badges, **From here**, **To here** and schedule access in the compact view. Expand for lines, times by direction and transfer details.
- **Show on street map** switches modes and centres a pin on the station’s geographic coordinates. This explicit action moves the street camera. The ordinary map toggle restores the previous view. Preserve the rail journey when switching back and forth.
- Tapping a line highlights it, fades unrelated lines and stations and opens an ordered list of stops with the line name and colour. Tapping empty space clears the selection.

## Agreed map and update design

- Render the schematic as native Flutter vectors using the official layout. Use the official SVG as the visual reference for checking station placement, labels and line paths.
- Keep [transito-mrt-data](https://github.com/TechSupportz/transito-mrt-data) separate from the server. Use GitHub Actions for generation and publication. Process the official PDF or SVG automatically and provide a visual review and correction workflow for exceptions.
- Source train connections from official route data where available. Maintain connectivity and visual geometry separately and publish them together as one versioned JSON file in Firebase Storage.
- Bundle a baseline with the app. Open the latest valid local version immediately, falling back to the baseline on a fresh install or invalid cache. Check for updates in the background and validate the whole download before replacing the local version.
- Automatically detect source changes, generate a candidate and run validation. A maintainer approves publication. Visual corrections are only needed when automatic conversion falls short.
- A timetable-only refresh may reuse approved geometry if station identities, service patterns and interchange mappings remain compatible. Validate and approve the entire combined file as usual.
- Publish compact service patterns and precomputed station schedules under a schema-specific path such as `mrt-map/v1.json.gz`. Keep raw trips in the generator. Follow the Route Distance Index’s daily metadata check on launch or resume, with a five-minute retry interval after failure.
- Check the remote content hash before downloading. Reject unsupported schema or app versions, disconnected active stations, missing service geometry and interchanges without reviewed transfer records. Validate a temporary file before an atomic replacement. Keep the last working version on failure.

## Agreed journey planning

- Derive directed [Train Service Patterns](../../GLOSSARY.md) from regular trips. Each leg must be rideable on one train. Count actual train changes, including changes within a line. Test Tanah Merah → Changi Airport (direct) and Bedok → Changi Airport (change at Tanah Merah). Preserve repeated stops and both advertised loop directions.
- **From here** marks the origin and collapses the panel to prompt “Select a destination on the map”. **To here** starts with the destination and prompts for an origin. Tapping a different station calculates the journey immediately and fits the full route above the panel.
- Provide Cancel during selection, Use nearest when an origin is needed and available, and Swap and Clear on results. A line tap cannot replace a pending or active journey. Empty space dismisses temporary details without erasing the trip. Choosing **From here** or **To here** in those details edits that endpoint and recalculates when the endpoints differ.
- Present each interchange as one selectable station, including split parent IDs such as BP6 and DT1. Apply walking allowances and tap-out instructions only when changing between the affected services. Starting or ending at the interchange incurs no such penalty.
- Show the selected journey’s estimated duration, stop count and transfers. Follow the bus route timeline pattern with line colours, train destinations, prominent transfer points and expandable intermediate stops.
- Draw the selected route once from origin to destination. Keep it in full colour, emphasise endpoints and interchanges, and leave intermediate stops visible. Fade unrelated lines and stations to roughly 20–30% opacity. Avoid continuous animation.
- Tapping a station during a journey temporarily shows station details. Provide a way back to the journey and preserve the selected route until explicitly cleared or replaced.
- Use fixed, schedule-derived running times and intermediate station dwell times for offline planning. Exclude train waits and routine walking. Add a walking allowance only for unusually long transfers such as Tampines between the Downtown and East West lines.
- Offer **Fastest** and **Fewest transfers**. Show a single route when both produce the same journey. Stop count is not a separate ranking.
- Prefer the option with fewer transfers by default if it is within three minutes of the fastest option. Keep the actual fastest journey selectable and leave both displayed estimates unchanged.
- Flag where riders must tap out and back in, including Newton, Tampines and Bukit Panjang.
- Omit live train timings, a departure-time selector and calculation of the last feasible departure for a whole journey.

## Station schedules

- Tapping a station reveals scheduled first and last trains, with last trains prioritised. Group departures by line, direction and terminating station so riders can see when a later train stops short. Distinguish loop services by direction and a via station when termini coincide.
- Put paired first and last times and the day selector in the scrollable station panel. Reuse the bus schedule row treatment and test a three-line interchange with large text.
- Compare departures for the current and preceding Singapore service dates using full GTFS times, including hours beyond 24. Keep preceding-day departures visible until they finish. Test the 28:57:21 departure at CC2 on the 5 December 2026 service day, which falls at 04:57:21 on 6 December. A fixed 04:00 cutoff would hide it.
- Default to the relevant Singapore service day. Retain departures that run past midnight, allow browsing other available days and mark departures whose scheduled time has passed.
- Exclude the final stop of a trip from departures even when the feed supplies a departure time there. Apply dated calendar exceptions before determining the first and last usable departures.

## Source investigation

The [LTA DataMall API guide, section 2.31](https://datamall.lta.gov.sg/content/dam/datamall/datasets/LTA_DataMall_API_User_Guide.pdf#page=56) documents the train GTFS feed. The inspected archive has 21,940 trips across six MRT lines, the airport branch and three LRT systems. It includes the Circle Line extension and both directions of the Sengkang and Punggol loops. Its calendar ends on 31 December 2026.

The feed includes ordered stops and scheduled times but lacks transfer rules and route shapes. Bukit Panjang uses separate parent stations for BP6 and DT1. Check station identities against the [official rail map](https://www.lta.gov.sg/content/ltagov/en/getting_around/public_transport/rail_network.html).

One trip (`NSL_SB_PH_BYD_402_4660`) runs only on 6 December 2026. Its sequence starts NS5 → NS1 → NS2 → NS3 → NS4 → NS5. It is the only occurrence of NS5 → NS1 in the archive. The usual journey from Yew Tee to Jurong East calls at Choa Chu Kang, Bukit Gombak and Bukit Batok. Use this as a regression case when deriving regular connections.

## Data exceptions

- Block publication on unresolved differences between regular service patterns and artwork. Report discrepancies for review and retain the previous published version. Treat exceptional services separately from regular network connections.
- Maintain long transfer allowances by station and line pair in the rail dataset. Check Tampines, Newton and Bukit Panjang individually. Use verified walking times where available and label estimates.
- Keep showing the last available timetable after expiry. Generate regular weekday, Saturday and Sunday templates from the latest recurring service period. Exclude one-off overrides. Use verified holiday exceptions where available. Otherwise label the fallback as a regular schedule with its source validity date. Keep scheduled time comparisons in Singapore time.
- Test the 31 December 2026 rollover, including trains still running after midnight. The Downtown Line weekday template must use the revision effective 2 December, even though the preceding version covers more days of the year.

## Motion and interaction checks

- Transform the two existing map layers without changing their layout or rebuilding station labels every frame. Keep the lower layer opaque to avoid exposing the background. Start the reveal when a schematic frame is ready. Only the active map receives gestures or accessibility focus.
- Keep the native iOS navigation bar outside the transformed layers. Drive the reveal from one interruptible controller. Check dense labels for double exposure before considering extra effects. Cache path geometry and dim unrelated lines by blending their colours into the map, so crossings show no seams.
- Use the map switch ease-out curve for a single 700 ms nearest-station pulse and a 450 ms journey reveal. Retarget dimming over 200 ms. A new selection lifts in over 200 ms while the previous one settles back. Under reduced motion use colour emphasis only for the highlight and journey.
- Fly the camera with zoom changing evenly on a log scale and the centre keeping pace with it, so the destination heads straight for its place instead of swinging out. When the panel's height settles mid-flight, bend the flight to the new framing rather than restarting it.
- Let a pan or pinch immediately take over from automatic camera movement. A new selection retargets from the current view. Skip the move if the station is already clear of the panel. Late location fixes must not pull a rider away from a manual selection.
- Keep the panel under the finger during drags. Dampen overscroll, ignore extra fingers during a panel drag and carry release velocity into an interruptible snap: a critically damped spring (stiffness 250) from the finger's speed. Use Cubic(0.32, 0.72, 0, 1) for tap-driven expansion. Position the camera using the target panel bounds without waiting for the panel to settle.
- Draw the route once on a new journey, in a separate overlay over the cached schematic. Show directions immediately. Switching alternatives, closing station details and returning to MRT mode must not replay the drawing. Cancel a pending reveal when its journey changes.
- With Flutter’s reduced motion setting, use a 200 ms opacity transition for the map switch. Apply camera and panel destinations immediately, preserve direct manipulation, and show the full route with colour emphasis. Keyboard actions apply immediately. Content swaps in the panel still fade (150 ms) and dimming still fades; slides and resizing apply at once.
- Panel content fades through: the outgoing header or body is gone by 40% of the 220 ms swap and the new one fills the rest, so the two never show together. Swapping the journey's ends slides the two rows past each other over 250 ms.
- Verify rapid toggles, interrupted panel snaps, pinch during camera fit, a cold offline start and both motion settings. Profile on a physical device with dense labels and active street tiles before judging frame pacing.
