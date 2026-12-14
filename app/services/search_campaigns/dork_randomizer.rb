# frozen_string_literal: true

module SearchCampaigns
  class DorkRandomizer
    def self.perform(query)
      return query if query.blank?

      DorkRandomizer::ParenthesizedOrShuffler.call(query.to_s)
    end
  end
end
