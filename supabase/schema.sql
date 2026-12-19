-- Cờ Tỷ Phú Việt Nam: realtime multiplayer schema
-- Run this file once in Supabase SQL Editor.
create extension if not exists pgcrypto;

create table if not exists public.game_rooms (
  id uuid primary key default gen_random_uuid(),
  room_code text not null unique,
  host_id uuid not null references auth.users(id) on delete cascade,
  is_public boolean not null default false,
  max_players integer not null check (max_players between 2 and 10),
  status text not null default 'waiting' check (status in ('waiting','playing','finished')),
  state jsonb not null default '{}'::jsonb,
  created_at timestamptz not null default now(),
  updated_at timestamptz not null default now()
);

create table if not exists public.game_room_players (
  room_id uuid not null references public.game_rooms(id) on delete cascade,
  user_id uuid not null references auth.users(id) on delete cascade,
  player_name text not null,
  joined_at timestamptz not null default now(),
  primary key (room_id, user_id)
);

create index if not exists game_rooms_public_waiting_idx
  on public.game_rooms (is_public, status, created_at desc);

alter table public.game_rooms enable row level security;
alter table public.game_room_players enable row level security;

grant select on public.game_rooms, public.game_room_players to authenticated;

create or replace function public.is_game_room_member(p_room_id uuid)
returns boolean language sql stable security definer set search_path=public,auth
as $$ select exists(select 1 from public.game_room_players where room_id=p_room_id and user_id=auth.uid()) $$;

create or replace function public.is_game_room_public_waiting(p_room_id uuid)
returns boolean language sql stable security definer set search_path=public,auth
as $$ select exists(select 1 from public.game_rooms where id=p_room_id and is_public=true and status='waiting') $$;

revoke all on function public.is_game_room_member(uuid) from public, anon;
revoke all on function public.is_game_room_public_waiting(uuid) from public, anon;
grant execute on function public.is_game_room_member(uuid) to authenticated;
grant execute on function public.is_game_room_public_waiting(uuid) to authenticated;

drop policy if exists "Read public waiting rooms or own rooms" on public.game_rooms;
create policy "Read public waiting rooms or own rooms"
on public.game_rooms for select to authenticated
using (is_game_room_member(id));

drop policy if exists "Read players in joined or public waiting rooms" on public.game_room_players;
create policy "Read players in joined or public waiting rooms"
on public.game_room_players for select to authenticated
using (public.is_game_room_member(room_id));

create or replace function public.create_game_room(
  p_player_name text,
  p_max_players integer,
  p_is_public boolean
) returns jsonb
language plpgsql
security definer
set search_path = public, auth
as $$
declare
  v_uid uuid := auth.uid();
  v_room public.game_rooms;
  v_code text;
  v_state jsonb;
  v_name text := left(trim(coalesce(p_player_name, '')), 18);
begin
  if v_uid is null then raise exception 'Bạn cần đăng nhập ẩn danh trước.'; end if;
  if length(v_name) < 1 then raise exception 'Hãy nhập tên người chơi.'; end if;
  if p_max_players < 2 or p_max_players > 10 then raise exception 'Số người chơi phải từ 2 đến 10.'; end if;

  loop
    v_code := upper(substr(md5(random()::text || clock_timestamp()::text || v_uid::text), 1, 6));
    exit when not exists (select 1 from public.game_rooms where room_code = v_code);
  end loop;

  v_state := jsonb_build_object(
    'players', jsonb_build_array(jsonb_build_object(
      'id', v_uid::text, 'name', v_name, 'token', '🔴', 'cash', 1500, 'pos', 0
    )),
    'turn', 0, 'rolled', false, 'started', false,
    'dice', jsonb_build_array(1, 1), 'logs', jsonb_build_array('Phòng đã được tạo. Đang chờ người chơi tham gia.'),
    'property_owners', '{}'::jsonb, 'pending_property', null
  );

  insert into public.game_rooms(room_code, host_id, is_public, max_players, status, state)
  values (v_code, v_uid, coalesce(p_is_public, false), p_max_players, 'waiting', v_state)
  returning * into v_room;

  insert into public.game_room_players(room_id, user_id, player_name)
  values (v_room.id, v_uid, v_name);

  return jsonb_build_object('room', to_jsonb(v_room), 'state', v_state);
end;
$$;

create or replace function public.join_game_room(
  p_room_code text,
  p_player_name text
) returns jsonb
language plpgsql
security definer
set search_path = public, auth
as $$
declare
  v_uid uuid := auth.uid();
  v_room public.game_rooms;
  v_state jsonb;
  v_players jsonb;
  v_name text := left(trim(coalesce(p_player_name, '')), 18);
  v_count integer;
  v_tokens text[] := array['🔴','🔵','🟢','🟡','🟣','🟠','⚫','⚪','🟤','💗'];
begin
  if v_uid is null then raise exception 'Bạn cần đăng nhập ẩn danh trước.'; end if;
  if length(v_name) < 1 then raise exception 'Hãy nhập tên người chơi.'; end if;

  select * into v_room from public.game_rooms
  where room_code = upper(trim(coalesce(p_room_code, '')))
  for update;
  if not found then raise exception 'Không tìm thấy phòng với mã này.'; end if;

  if exists(select 1 from public.game_room_players where room_id=v_room.id and user_id=v_uid) then
    return jsonb_build_object('room', to_jsonb(v_room), 'state', v_room.state);
  end if;
  if v_room.status <> 'waiting' then raise exception 'Ván chơi đã bắt đầu hoặc đã kết thúc.'; end if;

  v_state := v_room.state;
  v_players := coalesce(v_state->'players', '[]'::jsonb);
  v_count := jsonb_array_length(v_players);
  if v_count >= v_room.max_players then raise exception 'Phòng đã đủ người chơi.'; end if;

  insert into public.game_room_players(room_id, user_id, player_name)
  values (v_room.id, v_uid, v_name);

  v_players := v_players || jsonb_build_array(jsonb_build_object(
    'id', v_uid::text, 'name', v_name, 'token', v_tokens[v_count+1], 'cash', 1500, 'pos', 0
  ));
  v_state := jsonb_set(v_state, '{players}', v_players, true);
  v_state := jsonb_set(v_state, '{logs}', coalesce(v_state->'logs','[]'::jsonb) ||
    jsonb_build_array(to_jsonb(v_name || ' đã tham gia phòng.')), true);

  update public.game_rooms set state=v_state, updated_at=now()
  where id=v_room.id returning * into v_room;

  return jsonb_build_object('room', to_jsonb(v_room), 'state', v_state);
end;
$$;

create or replace function public.start_game_room(p_room_id uuid)
returns jsonb
language plpgsql
security definer
set search_path = public, auth
as $$
declare
  v_room public.game_rooms;
  v_state jsonb;
  v_count integer;
begin
  if auth.uid() is null then raise exception 'Bạn cần đăng nhập trước.'; end if;
  select * into v_room from public.game_rooms where id=p_room_id for update;
  if not found then raise exception 'Không tìm thấy phòng.'; end if;
  if v_room.host_id <> auth.uid() then raise exception 'Chỉ chủ phòng mới có thể bắt đầu.'; end if;
  if v_room.status <> 'waiting' then raise exception 'Phòng không còn ở trạng thái chờ.'; end if;
  v_count := jsonb_array_length(coalesce(v_room.state->'players','[]'::jsonb));
  if v_count < 2 then raise exception 'Cần ít nhất 2 người chơi để bắt đầu.'; end if;

  v_state := jsonb_set(v_room.state, '{started}', 'true'::jsonb, true);
  v_state := jsonb_set(v_state, '{logs}', coalesce(v_state->'logs','[]'::jsonb) ||
    jsonb_build_array(to_jsonb('Chủ phòng đã bắt đầu ván chơi.')), true);
  update public.game_rooms set status='playing', state=v_state, updated_at=now()
  where id=p_room_id returning * into v_room;
  return jsonb_build_object('room',to_jsonb(v_room),'state',v_state);
end;
$$;

create or replace function public.game_room_action(p_room_id uuid, p_action text)
returns jsonb
language plpgsql
security definer
set search_path = public, auth
as $$
declare
  v_room public.game_rooms;
  v_state jsonb;
  v_players jsonb;
  v_player jsonb;
  v_owner_player jsonb;
  v_owners jsonb;
  v_logs jsonb;
  v_turn integer;
  v_idx integer;
  v_old integer;
  v_new integer;
  v_d1 integer;
  v_d2 integer;
  v_cash integer;
  v_n integer;
  v_price integer;
  v_rent integer;
  v_owner text;
  v_i integer;
  v_delta integer;
begin
  if auth.uid() is null then raise exception 'Bạn cần đăng nhập trước.'; end if;
  select * into v_room from public.game_rooms where id=p_room_id for update;
  if not found then raise exception 'Không tìm thấy phòng.'; end if;
  if v_room.status <> 'playing' then raise exception 'Ván chơi chưa bắt đầu.'; end if;

  v_state := v_room.state;
  v_players := v_state->'players';
  v_turn := coalesce((v_state->>'turn')::integer,0);
  v_player := v_players->v_turn;
  if v_player->>'id' <> auth.uid()::text then raise exception 'Chưa đến lượt của bạn.'; end if;
  v_owners := coalesce(v_state->'property_owners','{}'::jsonb);
  v_logs := coalesce(v_state->'logs','[]'::jsonb);

  if p_action = 'roll' then
    if coalesce((v_state->>'rolled')::boolean,false) then raise exception 'Bạn đã tung xúc xắc.'; end if;
    v_d1 := 1 + floor(random()*6)::integer;
    v_d2 := 1 + floor(random()*6)::integer;
    v_old := coalesce((v_player->>'pos')::integer,0);
    v_new := (v_old + v_d1 + v_d2) % 76;
    v_cash := coalesce((v_player->>'cash')::integer,1500);
    if v_old + v_d1 + v_d2 >= 76 then
      v_cash := v_cash + 200;
      v_logs := v_logs || jsonb_build_array(to_jsonb((v_player->>'name') || ' đi qua Xuất phát, nhận 200 đồng.'));
    end if;

    if v_new = 0 then
      v_cash := v_cash + 200;
      v_logs := v_logs || jsonb_build_array(to_jsonb((v_player->>'name') || ' dừng tại Xuất phát, nhận 200 đồng.'));
    elsif v_new in (12,44) then
      v_cash := v_cash - 100;
      v_logs := v_logs || jsonb_build_array(to_jsonb((v_player->>'name') || ' nộp thuế 100 đồng.'));
    elsif v_new in (6,25,31,50,63,69,74) then
      v_delta := (array[-100,-80,50,100,150])[1+floor(random()*5)::integer];
      v_cash := v_cash + v_delta;
      v_logs := v_logs || jsonb_build_array(to_jsonb((v_player->>'name') || ' rút thẻ: ' ||
        case when v_delta >= 0 then 'nhận ' else 'trả ' end || abs(v_delta)::text || ' đồng.'));
    elsif v_new = 57 then
      v_new := 19;
      v_logs := v_logs || jsonb_build_array(to_jsonb((v_player->>'name') || ' bị đưa đến Nhà tù.'));
    elsif v_new in (19,38) then
      v_logs := v_logs || jsonb_build_array(to_jsonb((v_player->>'name') || ' dừng tại ' ||
        case when v_new=19 then 'Nhà tù.' else 'Bãi đỗ xe.' end));
    else
      v_owner := v_owners->>v_new::text;
      if v_owner is null then
        v_player := v_player || jsonb_build_object('pos',v_new,'cash',v_cash);
        v_players := jsonb_set(v_players, array[v_turn::text],v_player,true);
        v_state := jsonb_set(v_state,'{players}',v_players,true);
        v_state := jsonb_set(v_state,'{dice}',jsonb_build_array(v_d1,v_d2),true);
        v_state := jsonb_set(v_state,'{rolled}','true'::jsonb,true);
        v_state := jsonb_set(v_state,'{pending_property}',to_jsonb(v_new),true);
        v_state := jsonb_set(v_state,'{logs}',v_logs || jsonb_build_array(to_jsonb((v_player->>'name') || ' đến ' || 'ô đất ' || v_new::text || '.')),true);
        update public.game_rooms set state=v_state,updated_at=now() where id=p_room_id returning * into v_room;
        return jsonb_build_object('room',to_jsonb(v_room),'state',v_state);
      elsif v_owner <> auth.uid()::text then
        select count(*)::integer into v_n from generate_series(0,v_new-1) as g(i)
        where i not in (0,6,12,19,25,31,38,44,50,57,63,69,74);
        v_price := 100 + v_n*10;
        v_rent := greatest(20,round(v_price*0.18)::integer);
        v_cash := v_cash - v_rent;
        for v_i in 0..jsonb_array_length(v_players)-1 loop
          if v_players->v_i->>'id' = v_owner then
            v_owner_player := v_players->v_i;
            v_owner_player := v_owner_player || jsonb_build_object('cash',coalesce((v_owner_player->>'cash')::integer,1500)+v_rent);
            v_players := jsonb_set(v_players,array[v_i::text],v_owner_player,true);
          end if;
        end loop;
        v_logs := v_logs || jsonb_build_array(to_jsonb((v_player->>'name') || ' trả ' || v_rent::text || ' đồng tiền thuê.'));
      else
        v_logs := v_logs || jsonb_build_array(to_jsonb((v_player->>'name') || ' đến tỉnh đã sở hữu.'));
      end if;
    end if;

    v_player := v_players->v_turn;
    v_player := v_player || jsonb_build_object('pos',v_new,'cash',v_cash);
    v_players := jsonb_set(v_players,array[v_turn::text],v_player,true);
    v_state := jsonb_set(v_state,'{players}',v_players,true);
    v_state := jsonb_set(v_state,'{dice}',jsonb_build_array(v_d1,v_d2),true);
    v_state := jsonb_set(v_state,'{rolled}','false'::jsonb,true);
    v_state := jsonb_set(v_state,'{pending_property}','null'::jsonb,true);
    v_turn := (v_turn+1) % jsonb_array_length(v_players);
    v_state := jsonb_set(v_state,'{turn}',to_jsonb(v_turn),true);
    v_state := jsonb_set(v_state,'{logs}',v_logs,true);

  elsif p_action in ('buy','skip') then
    if not coalesce((v_state->>'rolled')::boolean,false) then raise exception 'Bạn chưa tung xúc xắc.'; end if;
    if v_state->'pending_property' is null or v_state->'pending_property' = 'null'::jsonb then
      raise exception 'Không có ô đất đang chờ xử lý.';
    end if;
    v_idx := (v_state->>'pending_property')::integer;
    select count(*)::integer into v_n from generate_series(0,v_idx-1) as g(i)
      where i not in (0,6,12,19,25,31,38,44,50,57,63,69,74);
    v_price := 100 + v_n*10;
    if p_action='buy' then
      if coalesce((v_player->>'cash')::integer,0) < v_price then raise exception 'Bạn không đủ tiền mua tỉnh này.'; end if;
      v_player := v_player || jsonb_build_object('cash',(v_player->>'cash')::integer-v_price);
      v_players := jsonb_set(v_players,array[v_turn::text],v_player,true);
      v_owners := jsonb_set(v_owners,array[v_idx::text],to_jsonb(auth.uid()::text),true);
      v_logs := v_logs || jsonb_build_array(to_jsonb((v_player->>'name') || ' mua tỉnh tại ô ' || v_idx::text || '.'));
    else
      v_logs := v_logs || jsonb_build_array(to_jsonb((v_player->>'name') || ' bỏ qua quyền mua đất.'));
    end if;
    v_turn := (v_turn+1) % jsonb_array_length(v_players);
    v_state := jsonb_set(v_state,'{players}',v_players,true);
    v_state := jsonb_set(v_state,'{property_owners}',v_owners,true);
    v_state := jsonb_set(v_state,'{pending_property}','null'::jsonb,true);
    v_state := jsonb_set(v_state,'{rolled}','false'::jsonb,true);
    v_state := jsonb_set(v_state,'{turn}',to_jsonb(v_turn),true);
    v_state := jsonb_set(v_state,'{logs}',v_logs,true);
  else
    raise exception 'Hành động không hợp lệ.';
  end if;

  update public.game_rooms set state=v_state,updated_at=now() where id=p_room_id returning * into v_room;
  return jsonb_build_object('room',to_jsonb(v_room),'state',v_state);
end;
$$;

revoke all on function public.create_game_room(text,integer,boolean) from public, anon;
revoke all on function public.join_game_room(text,text) from public, anon;
revoke all on function public.start_game_room(uuid) from public, anon;
revoke all on function public.game_room_action(uuid,text) from public, anon;
grant execute on function public.create_game_room(text,integer,boolean) to authenticated;
grant execute on function public.join_game_room(text,text) to authenticated;
grant execute on function public.start_game_room(uuid) to authenticated;
grant execute on function public.game_room_action(uuid,text) to authenticated;

do $$
begin
  alter publication supabase_realtime add table public.game_rooms;
exception when duplicate_object then null;
end $$;

-- Enable public-room discovery and joining; existing room data is preserved.
grant execute on function public.is_game_room_public_waiting(uuid) to authenticated;
drop policy if exists "Read private rooms only for members" on public.game_rooms;
drop policy if exists "Read public waiting rooms or own rooms" on public.game_rooms;
create policy "Read public waiting rooms or own rooms" on public.game_rooms for select to authenticated using (public.is_game_room_member(id) or public.is_game_room_public_waiting(id));
drop policy if exists "Read players in joined private rooms" on public.game_room_players;
drop policy if exists "Read players in joined or public waiting rooms" on public.game_room_players;
create policy "Read players in joined or public waiting rooms" on public.game_room_players for select to authenticated using (public.is_game_room_member(room_id) or public.is_game_room_public_waiting(room_id));
