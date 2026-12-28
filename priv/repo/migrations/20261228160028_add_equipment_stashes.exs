defmodule Yap.Repo.Migrations.AddEquipmentStashes do
  use Ecto.Migration

  def up do
    create table(:equipment_stashes, primary_key: false) do
      add :id, :binary_id, primary_key: true
      add :user_id, references(:users, type: :binary_id, on_delete: :delete_all), null: false
      add :name, :string, null: false
      add :active, :boolean, null: false, default: false
      add :standard, :boolean, null: false, default: false
      timestamps(type: :utc_datetime_usec)
    end

    create unique_index(:equipment_stashes, [:user_id, :id])
    create unique_index(:equipment_stashes, [:user_id, "lower(name)"], name: :stash_owner_name)

    create unique_index(:equipment_stashes, [:user_id],
             where: "active",
             name: :stash_owner_active
           )

    create unique_index(:equipment_stashes, [:user_id],
             where: "standard",
             name: :stash_owner_standard
           )

    execute """
    INSERT INTO equipment_stashes (id, user_id, name, active, standard, inserted_at, updated_at)
    SELECT gen_random_uuid(), u.id, s.name, s.active, NOT s.active, now(), now()
    FROM users u CROSS JOIN (VALUES ('Season 1', true), ('Standard', false)) AS s(name, active)
    """

    # Bind even builds without an equipment profile. A later season must not
    # change the inventory used when they first open Explore.
    for table <- ~w(builds equipment_collections) do
      execute "ALTER TABLE #{table} ADD COLUMN stash_id uuid"

      execute """
      UPDATE #{table} AS t SET stash_id = s.id
      FROM equipment_stashes s WHERE s.user_id = t.user_id AND s.active
      """

      execute """
      ALTER TABLE #{table} ALTER COLUMN stash_id SET NOT NULL,
      ADD CONSTRAINT #{table}_owned_stash FOREIGN KEY (user_id, stash_id)
      REFERENCES equipment_stashes (user_id, id)
      """
    end

    create index(:builds, [:user_id, :stash_id])

    execute """
    ALTER TABLE equipment_collections DROP CONSTRAINT equipment_collections_pkey,
    ADD PRIMARY KEY (user_id, stash_id, gear_revision)
    """
  end

  def down do
    # Reversing the initial backfill is safe. Once players organise stashes,
    # reducing the key to one inventory per export could erase that separation.
    execute """
    DO $$ BEGIN
      IF EXISTS (SELECT FROM equipment_stashes WHERE active = standard
                   OR (NOT standard AND name <> 'Season 1'))
        OR EXISTS (SELECT FROM equipment_collections c JOIN equipment_stashes s ON c.stash_id = s.id WHERE s.standard)
        OR EXISTS (SELECT FROM builds b JOIN equipment_stashes s ON b.stash_id = s.id WHERE s.standard)
      THEN
        RAISE EXCEPTION 'Cannot remove stashes after season changes';
      END IF;
    END $$;
    """

    execute """
    ALTER TABLE equipment_collections DROP CONSTRAINT equipment_collections_pkey,
    ADD PRIMARY KEY (user_id, gear_revision)
    """

    execute "ALTER TABLE equipment_collections DROP COLUMN stash_id"
    execute "ALTER TABLE builds DROP COLUMN stash_id"
    drop table(:equipment_stashes)
  end
end
