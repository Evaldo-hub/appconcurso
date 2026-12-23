-- Registro da limpeza de fixtures de teste do DNA das Bancas.
--
-- Contexto: na homologação (iezoljmignjvnpbmlgzc) foram removidos 18 perfis
-- sintéticos TESTE-COD05-CONC-% e 26 linhas de banca_perfil_auditoria associadas.
-- A remoção foi feita fora de migração, em transação única, com bypass temporário
-- restrito a esses fixtures na função banca_dna_auditoria_bloquear_alteracao, que foi
-- restaurada ao original em seguida.
--
-- Esta migração NÃO remove dados e NÃO altera triggers, funções ou políticas.
-- Ela apenas emite NOTICE se ainda houver fixtures de teste, para auditoria.

do $$
declare
  v_perfis integer;
begin
  select count(*) into v_perfis
  from public.banca_perfis
  where banca like 'TESTE-COD05-CONC-%';

  if v_perfis > 0 then
    raise notice 'DNA das Bancas: % perfil(is) de fixture TESTE-COD05-CONC-%% ainda presentes; revisar antes de produção.', v_perfis;
  end if;
end
$$;
