import SwiftUI

struct MachinesView: View {
    @Environment(VMController.self) private var vm
    @Environment(\.dismiss) private var dismiss
    @State private var creating = false
    @State private var renaming: Machine?
    @State private var deleting: Machine?
    @State private var editorError: String?
    @State private var name = ""
    @State private var distro = Distro.default

    var body: some View {
        NavigationStack {
            List {
                if let error = vm.machines.loadError {
                    Text(error).foregroundStyle(.secondary)
                } else if vm.machines.machines.isEmpty {
                    ContentUnavailableView("No Machines", systemImage: "desktopcomputer")
                }
                ForEach(vm.machines.machines) { machine in
                    let selected = vm.machines.activeID == machine.id
                    Button {
                        vm.switchTo(machine.id)
                        dismiss()
                    } label: {
                        HStack {
                            VStack(alignment: .leading) {
                                Text(machine.name)
                                Text(machine.distro.displayName)
                                    .font(.subheadline)
                                    .foregroundStyle(.secondary)
                            }
                            Spacer()
                            if selected {
                                Image(systemName: "checkmark").accessibilityLabel("Selected")
                            }
                        }
                    }
                    .foregroundStyle(.primary)
                    .contextMenu {
                        Button("Rename", systemImage: "pencil") {
                            name = machine.name
                            renaming = machine
                        }
                        Button("Delete", systemImage: "trash", role: .destructive) { deleting = machine }
                    }
                    .swipeActions {
                        Button("Delete", role: .destructive) { deleting = machine }
                        Button("Rename") {
                            name = machine.name
                            renaming = machine
                        }
                        .tint(.accentColor)
                    }
                }
            }
            .disabled(vm.transitioning)
            .navigationTitle("Machines")
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button("Done") { dismiss() }
                }
                ToolbarItem(placement: .primaryAction) {
                    Button {
                        name = ""
                        distro = .default
                        creating = true
                    } label: {
                        Label("Create Machine", systemImage: "plus")
                    }
                    .disabled(vm.transitioning || vm.machines.loadError != nil)
                }
            }
            .sheet(isPresented: $creating, onDismiss: { editorError = nil }) {
                editor("Create Machine", button: "Create", choosingDistro: true) {
                    try vm.createMachine(name: name, distro: distro)
                    creating = false
                }
            }
            .sheet(item: $renaming, onDismiss: { editorError = nil }) { machine in
                editor("Rename Machine", button: "Save", choosingDistro: false) {
                    try vm.machines.rename(id: machine.id, to: name)
                    renaming = nil
                }
            }
            .confirmationDialog("Delete Machine?", isPresented: Binding(
                get: { deleting != nil }, set: { if !$0 { deleting = nil } }
            ), titleVisibility: .visible, presenting: deleting) { machine in
                Button("Delete \(machine.name)", role: .destructive) { vm.deleteMachine(machine.id) }
            } message: { machine in
                Text("Delete all files and filesystem changes saved on \(machine.name)?")
            }
            .machineErrorAlert(vm)
        }
    }

    private func editor(_ title: String, button: String, choosingDistro: Bool, save: @escaping () throws -> Void) -> some View {
        NavigationStack {
            Form {
                TextField("Name", text: $name)
                if choosingDistro {
                    Picker("Distribution", selection: $distro) {
                        ForEach(Distro.allCases) { Text($0.displayName).tag($0) }
                    }
                }
                if let error = editorError {
                    Text(error).foregroundStyle(.red)
                }
            }
            .navigationTitle(title)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button("Cancel") {
                        creating = false
                        renaming = nil
                    }
                }
                ToolbarItem(placement: .confirmationAction) {
                    Button(button) {
                        do { try save() }
                        catch { editorError = error.localizedDescription }
                    }
                }
            }
        }
    }
}

extension View {
    func machineErrorAlert(_ vm: VMController) -> some View {
        alert("Machine Storage", isPresented: Binding(
            get: { vm.operationError != nil }, set: { if !$0 { vm.operationError = nil } }
        )) {
            Button("OK") { vm.operationError = nil }
        } message: {
            Text(vm.operationError ?? "")
        }
    }
}
