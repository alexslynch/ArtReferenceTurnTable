//
//  ContentView.swift
//  ArtReferenceTurnTable
//
//  Created by Alexander Lynch on 3/31/26.
//

import SwiftUI
import CoreImage
import CoreImage.CIFilterBuiltins
internal import Combine
internal import UniformTypeIdentifiers

// Shared Core Image Context for better performance during fast scrubbing
let sharedCIContext = CIContext(options: nil)
let availableFilters = ["None", "Sepia", "Monochrome", "Color Invert", "Vignette", "Comic Effect", "Pixelate", "Edges"]

// MARK: - Data Models

struct ImageSeries: Identifiable, Codable, Hashable {
    var id = UUID()
    var name: String
    var filePaths: [String]
    var filterName: String? // Added to persist the selected filter
}

class SeriesStore: ObservableObject {
    @Published var savedSeries: [ImageSeries] = []
    private let saveKey = "SavedImageSeries"
    
    init() { load() }
    
    func save() {
        if let encoded = try? JSONEncoder().encode(savedSeries) {
            UserDefaults.standard.set(encoded, forKey: saveKey)
        }
    }
    
    func load() {
        if let data = UserDefaults.standard.data(forKey: saveKey),
           let decoded = try? JSONDecoder().decode([ImageSeries].self, from: data) {
            self.savedSeries = decoded
        }
    }
    
    func addSeries(_ series: ImageSeries) {
        savedSeries.append(series)
        save()
    }
    
    func deleteSeries(at offsets: IndexSet) {
        savedSeries.remove(atOffsets: offsets)
        save()
    }
}

// MARK: - Main User Interface

struct ContentView: View {
    @StateObject private var store = SeriesStore()
    @State private var selectedSeriesID: UUID?
    
    var body: some View {
        NavigationSplitView {
            List(selection: $selectedSeriesID) {
                ForEach(store.savedSeries) { series in
                    Text(series.name).tag(series.id)
                }
                .onDelete(perform: store.deleteSeries)
            }
            .navigationTitle("My Sequences")
            .toolbar {
                ToolbarItem {
                    Button(action: createNewSeries) {
                        Label("Add Sequence", systemImage: "plus")
                    }
                }
            }
        } detail: {
            if let selectedID = selectedSeriesID,
               let index = store.savedSeries.firstIndex(where: { $0.id == selectedID }) {
                SequenceViewer(series: $store.savedSeries[index], onSave: store.save)
            } else {
                Text("Select or create a sequence from the sidebar.")
                    .foregroundColor(.secondary)
            }
        }
    }
    
    private func createNewSeries() {
        let newSeries = ImageSeries(name: "New Sequence \(store.savedSeries.count + 1)", filePaths: [])
        store.addSeries(newSeries)
        selectedSeriesID = newSeries.id
    }
}

// MARK: - Sequence Viewer & Interaction

struct SequenceViewer: View {
    @Binding var series: ImageSeries
    var onSave: () -> Void
    
    @State private var currentIndex: Int = 0
    @State private var dragSensitivity: CGFloat = 20.0
    @State private var accumulatedDrag: CGFloat = 0
    
    // Binding for the picker that handles the optional string gracefully
    private var currentFilter: Binding<String> {
        Binding(
            get: { series.filterName ?? "None" },
            set: {
                series.filterName = $0
                onSave()
            }
        )
    }
    
    var body: some View {
        VStack {
            // Header Controls
            HStack(spacing: 16) {
                TextField("Sequence Name", text: $series.name, onEditingChanged: { _ in onSave() })
                    .textFieldStyle(.roundedBorder)
                    .frame(maxWidth: 200)
                
                Picker("Filter:", selection: currentFilter) {
                    ForEach(availableFilters, id: \.self) { filter in
                        Text(filter).tag(filter)
                    }
                }
                .frame(maxWidth: 200)
                
                Spacer()
                
                Button("Select Images...") { selectFiles() }
                
                Text("\(series.filePaths.count) images")
                    .foregroundColor(.secondary)
            }
            .padding()
            
            Spacer()
            
            // Image Viewer
            if series.filePaths.isEmpty {
                Text("No images selected. Click 'Select Images...' to begin.")
                    .foregroundColor(.secondary)
            } else {
                if let processedImage = loadAndFilterImage(at: series.filePaths[currentIndex], filterName: currentFilter.wrappedValue) {
                    Image(nsImage: processedImage)
                        .resizable()
                        .scaledToFit()
                        .frame(maxWidth: .infinity, maxHeight: .infinity)
                        .background(Color.black.opacity(0.1))
                        .cornerRadius(8)
                        .gesture(
                            DragGesture()
                                .onChanged { value in handleDrag(translation: value.translation.width) }
                                .onEnded { _ in accumulatedDrag = 0 }
                        )
                        .animation(.none, value: currentIndex)
                } else {
                    Text("Error loading image. It may have been moved or deleted.")
                        .foregroundColor(.red)
                }
                
                Text("Image \(currentIndex + 1) of \(series.filePaths.count)")
                    .padding(.top, 8)
                    .foregroundColor(.secondary)
            }
            Spacer()
        }
        .padding()
        .onChange(of: series.id) { _ in currentIndex = 0 }
    }
    
    // MARK: - Logic & Image Processing
    
    private func selectFiles() {
        let panel = NSOpenPanel()
        panel.allowsMultipleSelection = true
        panel.canChooseDirectories = false
        panel.canChooseFiles = true
        panel.allowedContentTypes = [.image]
        
        if panel.runModal() == .OK {
            series.filePaths = panel.urls.map { $0.path }
            currentIndex = 0
            onSave()
        }
    }
    
    private func handleDrag(translation: CGFloat) {
        let difference = translation - accumulatedDrag
        if abs(difference) > dragSensitivity {
            if difference < 0 { nextImage() } else { prevImage() }
            accumulatedDrag = translation
        }
    }
    
    private func nextImage() {
        guard !series.filePaths.isEmpty else { return }
        currentIndex = (currentIndex < series.filePaths.count - 1) ? currentIndex + 1 : 0
    }
    
    private func prevImage() {
        guard !series.filePaths.isEmpty else { return }
        currentIndex = (currentIndex > 0) ? currentIndex - 1 : series.filePaths.count - 1
    }
    
    /// Loads the image from disk and applies the selected Core Image filter
    private func loadAndFilterImage(at path: String, filterName: String) -> NSImage? {
        guard let originalImage = NSImage(contentsOfFile: path) else { return nil }
        
        // If no filter is selected, just return the original immediately
        guard filterName != "None",
              let tiffData = originalImage.tiffRepresentation,
              let bitmapImage = NSBitmapImageRep(data: tiffData),
              let ciImage = CIImage(bitmapImageRep: bitmapImage) else {
            return originalImage
        }
        
        var filter: CIFilter?
        
        // Apply the requested filter using standard built-ins
        switch filterName {
        case "Sepia":
            let sepia = CIFilter.sepiaTone()
            sepia.inputImage = ciImage
            sepia.intensity = 0.9
            filter = sepia
        case "Monochrome":
            let mono = CIFilter.colorControls()
            mono.inputImage = ciImage
            mono.saturation = 0.0 // removes color
            filter = mono
        case "Color Invert":
            let invert = CIFilter.colorInvert()
            invert.inputImage = ciImage
            filter = invert
        case "Vignette":
            let vignette = CIFilter.vignette()
            vignette.inputImage = ciImage
            vignette.intensity = 2.0
            vignette.radius = 30.0
            filter = vignette
        case "Comic Effect":
            let comic = CIFilter.comicEffect()
            comic.inputImage = ciImage
            filter = comic
        case "Pixellate":
            let pixellate = CIFilter.pixellate()
            pixellate.inputImage = ciImage
            pixellate.scale = 20
            filter = pixellate
        case "Edges":
            let edges = CIFilter.edges()
            edges.inputImage = ciImage
            filter = edges
        default:
            return originalImage
        }
        
        // Render the filtered output back into an NSImage
        guard let outputImage = filter?.outputImage,
              let cgImage = sharedCIContext.createCGImage(outputImage, from: outputImage.extent) else {
            return originalImage
        }
        
        return NSImage(cgImage: cgImage, size: originalImage.size)
    }
}

#Preview {
    ContentView()
}
