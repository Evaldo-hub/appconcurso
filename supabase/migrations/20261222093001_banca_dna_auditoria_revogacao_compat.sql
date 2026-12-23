-- Ordered after documental_v2 and before block1a_hardening.
-- Allows the revocation event emitted by the following hardening migration.
alter table public.banca_dna_documental_auditoria
  drop constraint banca_dna_documental_auditoria_evento_check,
  add constraint banca_dna_documental_auditoria_evento_check
    check (evento in (
      'inventario_criado', 'inventario_substituido', 'confirmacao_criada',
      'confirmacao_revogada', 'revisao_exigida', 'documento_versao_criada',
      'documento_versao_ativada', 'documento_versao_revogada',
      'conflito_registrado', 'conflito_resolvido'
    ));
