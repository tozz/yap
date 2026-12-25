defmodule Yap.Repo.Migrations.CreateEquipmentCollections do
  use Ecto.Migration

  def change do
    # One private collection for compatible builds. Numeric unique IDs are
    # meaningful only inside the exact export that supplied them.
    create table(:equipment_collections, primary_key: false) do
      add :user_id, references(:users, type: :binary_id, on_delete: :delete_all),
        primary_key: true

      add :gear_revision, references(:gear_snapshots, type: :string, column: :revision),
        primary_key: true

      add :version, :bigint, null: false
      add :items, :map, null: false
      add :loadouts, :map, null: false
      timestamps(type: :utc_datetime_usec)
    end
  end
end
