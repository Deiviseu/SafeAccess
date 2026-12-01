-- =====================================================================
-- SafeAccess Sacchelli — Migration 06
-- Novo perfil de acesso: TERMINAL (computador que só lê o QR Code).
--
-- Fica sozinha neste arquivo porque o PostgreSQL só deixa usar um valor
-- novo de enum depois que o ALTER TYPE foi confirmado (commit).
-- Rode esta migration e só depois a 07.
--
-- Pré-requisito: migrations 01 a 05 já executadas.
-- Pode ser executada mais de uma vez (idempotente).
-- =====================================================================

alter type public.perfil_usuario add value if not exists 'terminal';

-- =====================================================================
-- FIM
-- =====================================================================
