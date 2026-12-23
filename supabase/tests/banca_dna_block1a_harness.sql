-- Synthetic prerequisites for local PostgreSQL only; this is not Supabase.
-- Run once on a disposable PostgreSQL database before the listed DNA migrations.
-- The port must match app.dna_expected_port. It intentionally refuses a
-- nonmatching endpoint or a database with existing DNA/auth/storage objects.

do $guard$
begin
  if current_setting('port') is distinct from current_setting('app.dna_expected_port', true) then
    raise exception 'Expected the PostgreSQL port named by app.dna_expected_port';
  end if;
  if exists (
    select 1 from pg_catalog.pg_class c
    join pg_catalog.pg_namespace n on n.oid = c.relnamespace
    where n.nspname = 'public' and c.relname like 'banca\_%' escape '\'
  ) then
    raise exception 'Public DNA objects already exist; use a fresh disposable database';
  end if;
  if exists (select 1 from pg_catalog.pg_namespace where nspname in ('auth', 'storage')) then
    raise exception 'Synthetic auth/storage schemas already exist; use a fresh disposable database';
  end if;
  if exists (
    select 1 from pg_catalog.pg_roles
    where rolname in ('anon', 'authenticated', 'service_role')
  ) then
    raise exception 'Supabase-like roles already exist; use a fresh standalone PostgreSQL cluster';
  end if;
end;
$guard$;

create role anon nologin;
create role authenticated nologin;
create role service_role nologin bypassrls;

create schema auth;
create table auth.users (
  id uuid primary key,
  created_at timestamptz not null default clock_timestamp()
);

create function auth.uid()
returns uuid
language sql
stable
as $$
  select nullif(current_setting('request.jwt.claim.sub', true), '')::uuid
$$;

grant usage on schema auth to public;
grant execute on function auth.uid() to public;

create table public.administradores (
  usuario_id uuid primary key references auth.users(id) on delete cascade
);
grant usage on schema public to anon, authenticated, service_role;

create schema storage;
create table storage.buckets (
  id text primary key,
  name text not null unique,
  public boolean not null default false,
  file_size_limit bigint,
  allowed_mime_types text[]
);
insert into storage.buckets (id, name, public, file_size_limit, allowed_mime_types)
values ('banca-dna-historicos', 'banca-dna-historicos', false, 20971520, array['application/pdf']);

create table storage.objects (
  id uuid primary key default gen_random_uuid(),
  bucket_id text not null references storage.buckets(id) on delete cascade,
  name text not null,
  created_at timestamptz not null default clock_timestamp(),
  unique (bucket_id, name)
);
alter table storage.objects enable row level security;
grant usage on schema storage to anon, authenticated, service_role;
