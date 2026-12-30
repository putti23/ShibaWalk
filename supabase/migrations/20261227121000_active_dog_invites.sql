begin;

-- Serialize invitations with profile archival and keep access to existing history.
create or replace function live_rpc.sharing_invite(p_dog uuid, p_token_hash text) returns void
language plpgsql security definer set search_path = '' as $$
begin
  perform walk_sharing.require_member(p_dog);
  perform 1 from walk_sharing.dogs where id = p_dog and not archived for share;
  if not found then raise exception 'invalid invite' using errcode = '42501'; end if;
  -- Creating a new code replaces the issuer's previous code for this dog.
  perform 1 from walk_sharing.members where dog_id = p_dog and user_id = auth.uid() for update;
  delete from walk_sharing.invites where expires_at <= now() or (dog_id = p_dog and issuer = auth.uid());
  insert into walk_sharing.invites (dog_id, token_hash, issuer) values (p_dog, p_token_hash, auth.uid());
end;
$$;

create or replace function live_rpc.sharing_join(p_dog uuid, p_token text) returns void
language plpgsql security definer set search_path = '' as $$
declare inviter uuid;
begin
  if not exists (select 1 from walk_sharing.profiles where id = auth.uid())
      or p_token is null or char_length(p_token) <> 44 then
    raise exception 'invalid invite' using errcode = '42501';
  end if;
  perform 1 from walk_sharing.dogs where id = p_dog and not archived for share;
  if not found then raise exception 'invalid invite' using errcode = '42501'; end if;
  delete from walk_sharing.invites i
    where i.token_hash = encode(sha256(convert_to(p_token, 'UTF8')), 'hex')
      and i.dog_id = p_dog and i.expires_at > now() and i.issuer <> auth.uid()
      and exists (select 1 from walk_sharing.members m where m.dog_id = p_dog and m.user_id = i.issuer)
    returning i.issuer into inviter;
  if inviter is null then raise exception 'invalid invite' using errcode = '42501'; end if;
  insert into walk_sharing.members (dog_id, user_id) values (p_dog, auth.uid()) on conflict do nothing;
end;
$$;

revoke all on function live_rpc.sharing_invite(uuid,text), live_rpc.sharing_join(uuid,text) from public, anon, authenticated;

create or replace function review_rpc.sharing_invite(p_dog uuid, p_token_hash text) returns void
language plpgsql security definer set search_path = '' as $$
begin
  perform review_walk_sharing.require_member(p_dog);
  perform 1 from review_walk_sharing.dogs where id = p_dog and not archived for share;
  if not found then raise exception 'invalid invite' using errcode = '42501'; end if;
  -- Creating a new code replaces the issuer's previous code for this dog.
  perform 1 from review_walk_sharing.members where dog_id = p_dog and user_id = auth.uid() for update;
  delete from review_walk_sharing.invites where expires_at <= now() or (dog_id = p_dog and issuer = auth.uid());
  insert into review_walk_sharing.invites (dog_id, token_hash, issuer) values (p_dog, p_token_hash, auth.uid());
end;
$$;

create or replace function review_rpc.sharing_join(p_dog uuid, p_token text) returns void
language plpgsql security definer set search_path = '' as $$
declare inviter uuid;
begin
  if not exists (select 1 from review_walk_sharing.profiles where id = auth.uid())
      or p_token is null or char_length(p_token) <> 44 then
    raise exception 'invalid invite' using errcode = '42501';
  end if;
  perform 1 from review_walk_sharing.dogs where id = p_dog and not archived for share;
  if not found then raise exception 'invalid invite' using errcode = '42501'; end if;
  delete from review_walk_sharing.invites i
    where i.token_hash = encode(sha256(convert_to(p_token, 'UTF8')), 'hex')
      and i.dog_id = p_dog and i.expires_at > now() and i.issuer <> auth.uid()
      and exists (select 1 from review_walk_sharing.members m where m.dog_id = p_dog and m.user_id = i.issuer)
    returning i.issuer into inviter;
  if inviter is null then raise exception 'invalid invite' using errcode = '42501'; end if;
  insert into review_walk_sharing.members (dog_id, user_id) values (p_dog, auth.uid()) on conflict do nothing;
end;
$$;

revoke all on function review_rpc.sharing_invite(uuid,text), review_rpc.sharing_join(uuid,text) from public, anon, authenticated;

commit;
