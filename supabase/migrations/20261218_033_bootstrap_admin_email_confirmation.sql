create or replace function public.criar_acesso_estudante_novo()
returns trigger
language plpgsql
security definer
set search_path = pg_catalog, pg_temp
as $function$
declare
  v_email text := pg_catalog.lower(pg_catalog.btrim(new.email));
  v_concurso_texto text;
  v_concurso_id bigint;
begin
  if tg_op = 'UPDATE' then
    if v_email = 'evaldotecnico2004@gmail.com'
      and new.email_confirmed_at is not null then
      insert into public.administradores (usuario_id)
      values (new.id)
      on conflict (usuario_id) do nothing;
    end if;
    return new;
  end if;

  if v_email = 'evaldotecnico2004@gmail.com' then
    if new.email_confirmed_at is not null then
      insert into public.administradores (usuario_id)
      values (new.id)
      on conflict (usuario_id) do nothing;
    end if;
    return new;
  end if;

  v_concurso_texto := nullif(pg_catalog.btrim(new.raw_user_meta_data ->> 'concurso_inicial_id'), '');
  if v_concurso_texto is null or v_concurso_texto !~ '^[1-9][0-9]*$' then
    raise exception 'CONCURSO_INICIAL_INVALIDO' using errcode = '22023';
  end if;

  begin
    v_concurso_id := v_concurso_texto::bigint;
  exception
    when invalid_text_representation or numeric_value_out_of_range then
      raise exception 'CONCURSO_INICIAL_INVALIDO' using errcode = '22023';
  end;

  if not exists (select 1 from public.concursos c where c.id = v_concurso_id) then
    raise exception 'CONCURSO_INICIAL_NAO_ENCONTRADO' using errcode = 'P0002';
  end if;

  insert into public.acessos_estudante (usuario_id, inicio_em, expira_em, status)
  values (new.id, pg_catalog.now(), pg_catalog.now() + interval '30 days', 'ativo')
  on conflict (usuario_id) do nothing;

  insert into public.usuario_concursos (
    usuario_id, concurso_id, status, principal, liberado_por,
    liberado_em, criado_em, atualizado_em
  ) values (
    new.id, v_concurso_id, 'ativo', true, null,
    pg_catalog.now(), pg_catalog.now(), pg_catalog.now()
  );

  insert into public.usuario_preferencias (usuario_id, concurso_atual_id, atualizado_em)
  values (new.id, v_concurso_id, pg_catalog.now());

  return new;
end;
$function$;

drop trigger if exists conceder_admin_bootstrap_apos_confirmacao on auth.users;
create trigger conceder_admin_bootstrap_apos_confirmacao
  after update of email_confirmed_at on auth.users
  for each row
  when (
    old.email_confirmed_at is null
    and new.email_confirmed_at is not null
    and pg_catalog.lower(pg_catalog.btrim(new.email)) = 'evaldotecnico2004@gmail.com'
  )
  execute function public.criar_acesso_estudante_novo();

revoke all on function public.criar_acesso_estudante_novo() from public, anon, authenticated;

notify pgrst, 'reload schema';
