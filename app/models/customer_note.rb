# Notas y tareas internas del equipo Agendia sobre un cliente.
class CustomerNote < ApplicationRecord
  belongs_to :organization
  belongs_to :author, class_name: "User"

  enum :kind, { note: 0, task: 1 }

  validates :body, presence: true, length: { maximum: 5_000 }

  scope :open_tasks, -> { task.where(completed_at: nil) }
end
