class AddSubscriptionsToMembersAndStripeConfigs < ActiveRecord::Migration[8.0]
  def up
    add_column :members, :plan, :string, default: "free", null: false
    add_column :members, :stripe_subscription_id, :string
    add_column :members, :subscription_status, :string
    add_column :members, :current_period_end, :datetime
    add_column :members, :cancel_at_period_end, :boolean, default: false, null: false
    add_index :members, :stripe_subscription_id

    # Existing paid members (tier = 1) were all one-time lifetime purchases.
    execute "UPDATE members SET plan = 'lifetime' WHERE tier = 1"

    add_column :stripe_configs, :monthly_price_id_test, :string
    add_column :stripe_configs, :monthly_price_id_live, :string
    add_column :stripe_configs, :annual_price_id_test, :string
    add_column :stripe_configs, :annual_price_id_live, :string
  end

  def down
    remove_column :stripe_configs, :annual_price_id_live
    remove_column :stripe_configs, :annual_price_id_test
    remove_column :stripe_configs, :monthly_price_id_live
    remove_column :stripe_configs, :monthly_price_id_test

    remove_index :members, :stripe_subscription_id
    remove_column :members, :cancel_at_period_end
    remove_column :members, :current_period_end
    remove_column :members, :subscription_status
    remove_column :members, :stripe_subscription_id
    remove_column :members, :plan
  end
end
