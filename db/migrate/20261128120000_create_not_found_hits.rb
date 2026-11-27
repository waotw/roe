# Addresses visitors asked for that didn't exist (the 404 list, Admin → 404s).
# In the database, not site/: each side keeps its own, and Site Sync never
# carries it. NotFoundHit keeps it to NotFoundHit::LIMIT rows.
class CreateNotFoundHits < ActiveRecord::Migration[8.1]
  def change
    create_table :not_found_hits do |t|
      t.string :path, null: false
      t.integer :hits, null: false, default: 0
      t.string :referrer
      t.datetime :first_seen_at, null: false
      t.datetime :last_seen_at, null: false
      t.datetime :ignored_at
    end
    add_index :not_found_hits, :path, unique: true
    add_index :not_found_hits, :last_seen_at
  end
end
