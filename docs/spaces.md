# Spaces and profiles

Spaces split browsing into places ("Home", "Work", "Uni"), as in Arc. Each has its own pins, pages,
shelf, name, icon and colour, and can use its own Chromium profile.

## Model (shared store)

Spaces are opt-in. A shell that creates none (the Mac app) behaves exactly as before.

| Thing | Belongs to | Notes |
| --- | --- | --- |
| `Space` | the store | name, icon (emoji or SF Symbol), 0–3 colours, profile, link rules |
| `SpaceProfile` | the store | a name; `nil` everywhere means the default profile |
| Pages, selection, split, group focus | window × space | the active space is `window.sites`; the others are parked in `window.parked` |
| Pins, pin folders | a space | `shared` shows a pin in every space with the same profile (Arc's favourites) |
| Shelf entries | a space | one per site per space; restoring goes back to that space |
| Closed pages | a space | ⇧⌘T switches back to it |
| History, search suggestions | a profile | a space only sees its own profile's history |
| Saved passwords, cookies, logins, extensions | a profile | |
| Bookmarks, groups, site usage | global | |

Why park pages in the window instead of tagging them: everything that draws or acts on a bar
(layout, sidebar, ⌘1–9, fading, groups, split) already works on `window.sites`, so it works on the
active space unchanged. A page in a parked space is changed by showing its space on the window value,
running the same code, and switching back before any event is delivered.

Parked pages keep their Chromium browsers (switching is instant) and keep fading; each space's
current page never fades away while it waits. Private windows have no spaces and no pins.

The first launch with spaces makes "Home" from what is there: every window, pin and shelf entry
moves into it, on the default profile, with the app's accent. Older state files still load, and the
new fields are optional.

## Profiles (Chromium)

The default profile is `Chromium/Default`, as before. Chromium would otherwise start on the profile used
last (`profile.last_used` in `Local State`), and CEF makes that the global context, so the app passes
`--profile-directory=Default`. Without it, a run that ended in a space on another profile gave the
default space's pages that space's cookies and sign-ins next time. Every other profile is a CEF request context
with its own `cache_path`, `Chromium/Profile-<id>`, a direct child of the root cache path as Chrome
requires. A profile is created asynchronously, so a browser asked for before it is ready is made when
it is. Preferences are applied to each profile. Extensions are installed per profile, and Plinth's
password vault uses a Keychain service per profile.

Moving a page (or pin) to a space with another profile closes its browser and loads the address again
there: cookies don't come with it. Deleting a space puts its pages and pins on the destination
space's shelf. Deleting a profile is only offered once no space uses it; its folder is removed at the
next launch.

## Switching and moving

- ⌃1–⌃9 for the space in that position; ⌥⌘← and ⌥⌘→ for the one before and after.
- A two-finger horizontal swipe over the sidebar, or over the dock's strip.
- The switcher: at the foot of the sidebar, or in the top strip with the dock.
- Move a page, site or pin: the Spaces menu, or its context menu.
- Search finds open, pinned and shelved pages in every space and switches to theirs.

## Where links open

A space can claim websites (`github.com`, and its subdomains) and apps (by bundle ID). A link from
another app goes to the space that claims the app, else the one that claims the site, else today's
behaviour (the mini window). A new page typed into the command bar goes to the space that claims its
site. Links clicked inside a page never jump spaces. A domain rule wins over a longer-standing one
only by being more specific.

## Not covered

- iCloud sync (off in released builds) syncs only the first space's pins and shelf and the default
  profile's history; other spaces stay on the Mac.
- A window keeps its own pages in each space; two windows on one space don't mirror each other.
