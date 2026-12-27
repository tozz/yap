defmodule Yap.Repo.Migrations.CreateItemExclusionLists do
  use Ecto.Migration

  def change do
    create table(:item_exclusion_lists, primary_key: false) do
      add :id, :binary_id, primary_key: true
      add :user_id, references(:users, type: :binary_id, on_delete: :delete_all), null: false

      add :gear_revision, references(:gear_snapshots, type: :string, column: :revision),
        null: false

      add :name, :string, null: false
      add :items, {:array, :text}, null: false
      timestamps(type: :utc_datetime_usec, updated_at: false)
    end

    create unique_index(:item_exclusion_lists, [:user_id, "lower(name)"],
             name: :item_exclusion_owner_name
           )
  end
end
