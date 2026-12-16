# frozen_string_literal: true

module Flightdeck
  class BatchesController < ApplicationController
    rescue_from BatchesQuery::InvalidState, with: :unknown_state
    rescue_from ActiveRecord::RecordNotFound, with: :batch_gone

    before_action :require_batches!

    def index
      @query = BatchesQuery.new(state: params[:state], before_id: params[:before_id])
      @rows = @query.rows
      @state_counts = BatchesQuery.state_counts
    end

    def show
      @batch = BatchDetail.find(params[:id])
      @jobs_query = JobsQuery.new(batch_id: @batch.id, before_id: params[:before_id])
      @rows = @jobs_query.rows
    end

    private
      def require_batches!
        return if BatchesQuery.available?

        redirect_to root_path, alert: "Batches are not available on this Solid Queue installation."
      end

      def unknown_state
        redirect_to batches_path, alert: "Unknown batch state."
      end

      def batch_gone
        if request.headers["Turbo-Frame"] == "fd-batch"
          render :gone, layout: false
        else
          redirect_to batches_path, alert: "That batch no longer exists."
        end
      end
  end
end
