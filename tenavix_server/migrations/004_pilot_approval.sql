-- Tenavix DEMO pilot approval gate.
-- Existing accounts remain unapproved by default; administrators retain access.
-- Registration uses status='pending', so extend the original users status check.
BEGIN;

ALTER TABLE users
  ADD COLUMN IF NOT EXISTS pilot_approved BOOLEAN NOT NULL DEFAULT FALSE;

ALTER TABLE users
  DROP CONSTRAINT IF EXISTS users_status_check;

ALTER TABLE users
  ADD CONSTRAINT users_status_check
  CHECK (status IN ('pending', 'active', 'suspended', 'deleted'));

UPDATE users u
SET pilot_approved = TRUE
WHERE EXISTS (
  SELECT 1
  FROM user_roles ur
  JOIN roles r ON r.id = ur.role_id
  WHERE ur.user_id = u.id AND r.name = 'ADMIN'
);

COMMIT;
