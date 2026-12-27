class Core::Ts::CopilotSidecarAdapter
  def initialize(account_user, conversation)
    @account = account_user.account
    @user = account_user.user
    @conversation = conversation
    @context = { account: @account, user: @user, account_user: account_user }
  end

  def perform(task)
    authorize!(task)
    service_for(task).perform
  end

  def authorize!(task)
    raise Pundit::NotAuthorizedError unless @account.active? && @account.feature_enabled?('captain_tasks')
    raise Pundit::NotAuthorizedError unless ConversationPolicy.new(@context, @conversation).show?
    raise Pundit::NotAuthorizedError unless Captain::TasksPolicy.new(@context, nil).public_send("#{task}?")
  end

  private

  def service_for(task)
    options = { account: @account, conversation_display_id: @conversation.display_id }
    case task
    when 'summarize'
      Captain::SummaryService.new(**options)
    when 'reply_suggestion'
      Captain::ReplySuggestionService.new(**options, user: @user)
    end
  end
end
