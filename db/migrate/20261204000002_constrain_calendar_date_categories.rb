class ConstrainCalendarDateCategories < ActiveRecord::Migration[8.1]
  def change
    add_check_constraint :federal_calendars, <<~SQL.squish,
      NOT jsonb_path_exists(transfers, '$[*] ? (@.to == $holidays[*])',
        jsonb_build_object('holidays', to_jsonb(public_holidays)))
    SQL
      name: "federal_calendars_no_transfers_to_holidays", validate: false

    add_check_constraint :regional_calendars, "NOT (public_holidays && additional_days_off)",
      name: "regional_calendars_distinct_day_categories", validate: false
  end
end
