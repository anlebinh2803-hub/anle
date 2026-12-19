# Supabase setup — Cờ Tỷ Phú Việt Nam

The browser client is already configured in `index.html` with the project's Supabase URL and publishable key. The key is intended for browser use; database access is protected by RLS and RPC functions.

## One-time Supabase setup

1. Open the Supabase project dashboard.
2. Go to **Authentication → Sign In / Providers** (the label may appear as **Sign In Methods**).
3. Enable **Anonymous Sign-Ins** and save.
4. Open **SQL Editor → New query**.
5. Copy the complete contents of `supabase/schema.sql` from this repository into the SQL editor and click **Run**.
6. Confirm that the tables `game_rooms` and `game_room_players` exist under **Table Editor**.

The SQL creates the tables, RLS policies, realtime publication entry, and RPC functions used by the game. Do not disable RLS and do not put a secret/service-role key in the website.

## Multiplayer behavior

- Create private rooms with a six-character code and shareable URL.
- Create public waiting rooms discoverable from the lobby.
- Choose a room capacity from 2 to 10 players.
- The room creator is the host and starts the game once at least two players have joined.
- Dice rolls, turns, cash, province ownership, and logs are stored in the room state and broadcast through Supabase Realtime.
- Only the player whose turn it is can submit a roll or resolve a pending purchase.

## Important

This is an initial realtime multiplayer implementation. Anonymous browser identities are stored in that browser's Supabase session. If a player clears site data or changes browser/device, they receive a new identity; account-based recovery and reconnecting across devices are not implemented yet. Rooms currently have no automatic expiry/cleanup, and the existing experimental board rules (tax/chance/jail) are intentionally kept simple.
