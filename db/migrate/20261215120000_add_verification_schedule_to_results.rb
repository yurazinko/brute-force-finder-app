# frozen_string_literal: true

# Gives the verification pipeline an explicit retry budget and lease.
#
# * verification_attempts  - completed retry chains that ended in a transient failure
# * next_verification_at   - when the stale sweep may pick this row up again.
#                            NULL on an unverified_* row means "do not retry" (terminal).
#                            While a job is queued/running it doubles as a lease so the
#                            sweep cannot enqueue a duplicate.
class AddVerificationScheduleToResults < ActiveRecord::Migration[8.1]
  def change
    add_column :results, :verification_attempts, :integer, null: false, default: 0
    add_column :results, :next_verification_at, :datetime
    add_index :results, :next_verification_at,
              where: "next_verification_at IS NOT NULL",
              name: "idx_results_next_verification_at"
  end
end
