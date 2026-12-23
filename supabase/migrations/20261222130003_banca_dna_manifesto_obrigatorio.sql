-- COD-02: manifesto de decisões obrigatório para inventários novos.
-- Inventários existentes permanecem com exige_manifesto = false (sem exigência retroativa).
-- Inventários criados a partir desta migração recebem exige_manifesto = true por default.

alter table public.banca_dna_inventarios
  add column exige_manifesto boolean not null default false;

alter table public.banca_dna_inventarios
  alter column exige_manifesto set default true;

create function public.banca_dna_exigir_manifesto_conclusao()
returns trigger
language plpgsql
security definer
set search_path = pg_catalog, pg_temp
as $$
declare
  v_inventario uuid;
  v_exige boolean;
  v_hash text;
begin
  select s.inventario_id into v_inventario
  from public.banca_dna_tarefa_documentos s
  where s.tarefa_id = new.tarefa_id and s.tipo = 'prova';
  if not found or v_inventario is null then
    raise exception 'Inventario humano do snapshot ainda nao vinculado'
      using errcode = '23514';
  end if;

  select i.exige_manifesto into v_exige
  from public.banca_dna_inventarios i
  where i.id = v_inventario;
  if v_exige is not true then
    return new;
  end if;

  v_hash := encode(
    extensions.digest(
      convert_to(public.banca_dna_manifesto_payload_interno(v_inventario)::text, 'UTF8'),
      'sha256'
    ),
    'hex'
  );
  if not exists (
    select 1
    from public.banca_dna_manifestos_decisoes m
    where m.inventario_id = v_inventario
      and m.payload_sha256 = v_hash
  ) then
    raise exception 'Manifesto de decisoes ausente ou desatualizado'
      using errcode = '23514';
  end if;
  return new;
end;
$$;

create trigger banca_dna_conclusao_exige_manifesto
  before insert on public.banca_dna_extracoes_concluidas
  for each row execute function public.banca_dna_exigir_manifesto_conclusao();

revoke all on function public.banca_dna_exigir_manifesto_conclusao()
  from public, anon, authenticated, service_role;
